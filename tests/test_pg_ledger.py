"""Cash ledger, budget and reset rules (Postgres). Runs when CAMPUSFEST_PG_DSN is set.

Covers the review findings: the primary KPI counts only cash received before the festival;
snapshot cutoffs apply to every cash figure; payments cannot predate their invoice, hit a void
invoice, exceed the balance, or race past the balance check; withdrawn deals keep receipts and
are flagged; reset restores budgets, campaigns and team plans.
"""
import os
import threading

import pytest

DSN = os.environ.get("CAMPUSFEST_PG_DSN")
pytestmark = pytest.mark.skipif(not DSN, reason="CAMPUSFEST_PG_DSN not set")


@pytest.fixture
def pg():
    import psycopg
    c = psycopg.connect(DSN, autocommit=True)
    c.execute("SELECT app_reset_to_source()")
    yield c
    c.execute("SELECT app_reset_to_source()")
    c.close()


def one(pg, q, *a):
    return pg.execute(q, a).fetchone()[0]


def confirmed_cash_deal(pg, before="2025-03-01"):
    """A cash deal confirmed by `before` that is still confirmed at the end."""
    return one(pg, """SELECT o.opportunity_id FROM opps_asof(%s::date) o
                      JOIN opps_asof('2025-04-20') f USING (opportunity_id)
                      WHERE o.stage='partner_confirmed' AND o.support_type='cash' AND f.stage='partner_confirmed'
                      ORDER BY o.opportunity_id LIMIT 1""", before)


def invoice(pg, opp, amount, issued="2025-03-05", due="2025-03-20"):
    return one(pg, "SELECT app_create_invoice(%s, %s, %s::date, %s::date)", opp, amount, issued, due)["invoice_id"]


def raises(pg, fn, *args, match=""):
    import psycopg
    with pytest.raises(psycopg.errors.RaiseException) as e:
        pg.execute(f"SELECT {fn}({','.join(['%s'] * len(args))})", args)
    assert match in str(e.value), str(e.value)


# ---------------------------------------------------------------- P0: primary KPI = before the festival
def test_primary_kpi_counts_only_pre_festival_cash(pg):
    """Reviewer's case: one receipt before the festival, one after; viewed on 20 April."""
    opp = confirmed_cash_deal(pg)
    value = one(pg, "SELECT confirmed_value_inr FROM opps_asof('2025-04-20') WHERE opportunity_id=%s", opp)
    pre, post = value * 2 // 3, value - value * 2 // 3
    inv = invoice(pg, opp, value)
    pg.execute("SELECT app_record_payment(%s, %s, '2025-04-10')", (inv, pre))
    w = one(pg, "SELECT app_record_payment(%s, %s, '2025-04-15')", inv, post)
    assert "after the festival" in w["warning"]
    k = one(pg, "SELECT kpis('2025-04-20')")
    assert k["cash_collected_inr"] == pre                  # the objective
    assert k["cash_collected_after_festival_inr"] == post
    assert k["cash_collected_total_inr"] == value
    assert k["cash_collected_before_festival_recorded_inr"] == pre
    cs = one(pg, "SELECT cash_summary('2025-04-20')")
    assert (cs["collected_before_festival_inr"], cs["collected_after_festival_inr"], cs["collected_total_inr"]) == (pre, post, value)
    deal = next(d for d in cs["deals"] if d["opportunity_id"] == opp)
    assert (deal["collected_before_festival_inr"], deal["collected_total_inr"]) == (pre, value)


def test_cash_figures_respect_snapshot_cutoff(pg):
    opp = confirmed_cash_deal(pg)
    inv = invoice(pg, opp, 50000)
    pg.execute("SELECT app_record_payment(%s, 50000, '2025-04-09')", (inv,))
    early = one(pg, "SELECT cash_summary('2025-04-08')")
    assert early["any_payment_records"] is False and early["collected_total_inr"] == 0
    assert one(pg, "SELECT kpis('2025-04-08')")["cash_collected_inr"] is None
    assert one(pg, "SELECT cash_summary('2025-04-09')")["any_payment_records"] is True
    assert one(pg, "SELECT kpis('2025-04-09')")["cash_collected_inr"] == 50000


def test_simulated_and_recorded_are_separated(pg):
    opp = confirmed_cash_deal(pg)
    a = one(pg, "SELECT app_create_invoice(%s, 60000, '2025-03-05', '2025-03-20', NULL, 'simulated')", opp)["invoice_id"]
    b = invoice(pg, opp, 40000)
    pg.execute("SELECT app_record_payment(%s, 60000, '2025-03-10', 'simulated')", (a,))
    pg.execute("SELECT app_record_payment(%s, 40000, '2025-03-11')", (b,))
    k = one(pg, "SELECT kpis('2025-04-20')")
    assert (k["cash_collected_before_festival_recorded_inr"], k["cash_collected_before_festival_simulated_inr"]) == (40000, 60000)


# ---------------------------------------------------------------- ledger validation
def test_payment_before_invoice_is_rejected(pg):
    inv = invoice(pg, confirmed_cash_deal(pg), 50000, issued="2025-03-10")
    raises(pg, "app_record_payment", inv, 50000, "2025-03-09", match="before invoice")


def test_payment_over_balance_is_rejected(pg):
    inv = invoice(pg, confirmed_cash_deal(pg), 50000)
    pg.execute("SELECT app_record_payment(%s, 30000, '2025-03-10')", (inv,))
    raises(pg, "app_record_payment", inv, 30000, "2025-03-11", match="exceeds outstanding")


def test_void_invoice_rules(pg):
    opp = confirmed_cash_deal(pg)
    inv = invoice(pg, opp, 50000)
    pg.execute("SELECT app_void_invoice(%s, 'issued in error')", (inv,))
    raises(pg, "app_record_payment", inv, 10000, "2025-03-10", match="void")
    inv2 = invoice(pg, opp, 50000)  # voided amount no longer counts against the confirmed value
    pg.execute("SELECT app_record_payment(%s, 10000, '2025-03-10')", (inv2,))
    raises(pg, "app_void_invoice", inv2, "x", match="payments recorded")


def test_invoice_rules(pg):
    opp = confirmed_cash_deal(pg)
    raises(pg, "app_create_invoice", opp, 1000, "2025-03-10", "2025-03-01", match="before the issue date")
    raises(pg, "app_create_invoice", opp, 10**9, "2025-03-10", "2025-03-20", match="exceed confirmed value")


def test_concurrent_payments_cannot_exceed_balance():
    import psycopg
    setup = psycopg.connect(DSN, autocommit=True)
    setup.execute("SELECT app_reset_to_source()")
    inv = invoice(setup, confirmed_cash_deal(setup), 50000)
    results, barrier = [], threading.Barrier(2)

    def pay():
        with psycopg.connect(DSN, autocommit=True) as c:
            barrier.wait()
            try:
                c.execute("SELECT app_record_payment(%s, 50000, '2025-03-10')", (inv,))
                results.append("ok")
            except psycopg.errors.RaiseException:
                results.append("rejected")

    threads = [threading.Thread(target=pay) for _ in range(2)]
    [t.start() for t in threads]
    [t.join() for t in threads]
    assert sorted(results) == ["ok", "rejected"]
    assert one(setup, "SELECT sum(amount_inr) FROM payments WHERE invoice_id=%s", inv) == 50000
    setup.execute("SELECT app_reset_to_source()")
    setup.close()


def test_withdrawn_deal_keeps_receipts_and_is_flagged(pg):
    opp = confirmed_cash_deal(pg)
    inv = invoice(pg, opp, 50000)
    pg.execute("SELECT app_record_payment(%s, 50000, '2025-03-10')", (inv,))
    pg.execute("SELECT app_set_opportunity_stage(%s, 'withdrawn', '2025-04-01')", (opp,))
    cs = one(pg, "SELECT cash_summary('2025-04-05')")
    flagged = {r["opportunity_id"]: r for r in cs["receipts_on_unconfirmed_deals"]}
    assert flagged[opp]["received_inr"] == 50000 and flagged[opp]["stage"] == "withdrawn"
    assert cs["collected_total_inr"] == 50000  # receipt preserved
    assert opp not in {d["opportunity_id"] for d in cs["deals"]}


# ---------------------------------------------------------------- budget, team, campaigns, reset
def test_budget_and_team_warnings(pg):
    r = one(pg, "SELECT app_upsert_budget_line(NULL, 'Extra creator fees', 'S3', 20000, 0, 0)")
    assert "exceed the approved budget" in r["warning"]
    r = one(pg, "SELECT app_set_allocation('T01', 'S4', 20)")
    assert "exceeds" in r["warning"]
    rs = one(pg, "SELECT resource_summary()")
    assert rs["planned_inr"] == 120000 and rs["unallocated_inr"] == -20000
    assert next(t for t in rs["team"] if t["owner_id"] == "T01")["over_allocated"] is True


def test_reset_restores_plans_budgets_and_campaigns(pg):
    base_rs = one(pg, "SELECT resource_summary()")
    pg.execute("SELECT app_set_campaign_plan('SC01', 'paused', 'stop', 'test', 5000)")
    c = one(pg, "SELECT app_create_campaign('Alumni dinner series', 'introduction', 'T01', '2025-02-01', '2025-03-15')")
    pg.execute("SELECT app_upsert_budget_line((SELECT min(line_id) FROM budget_lines), NULL, NULL, NULL, 5000, 3000)")
    pg.execute("SELECT app_set_team_member(NULL, 'New closer', 'Closer', 8)")
    assert one(pg, "SELECT count(*) FROM sponsor_campaigns") == 7
    pg.execute("SELECT app_reset_to_source()")
    assert one(pg, "SELECT count(*) FROM sponsor_campaigns") == 6
    assert one(pg, "SELECT count(*) FROM team") == 6  # 4 historical owners + 2 planned recruits
    assert one(pg, "SELECT count(*) FROM team WHERE source = 'plan'") == 2
    assert one(pg, "SELECT sum(hours_per_week) FROM team") == 60
    plan = pg.execute("SELECT status, decision, budget_inr FROM campaign_plan WHERE sponsor_campaign_id='SC01'").fetchone()
    assert plan == ("active", None, 0)
    rs = one(pg, "SELECT resource_summary()")
    for k in ("planned_inr", "committed_inr", "spent_inr", "hours_available_per_week", "hours_allocated_per_week"):
        assert rs[k] == base_rs[k], k
    assert c["sponsor_campaign_id"].startswith("SC-APP")


def test_forecast_calibration_matches_reference(pg):
    """The forecast's calibration inputs agree with Reference A."""
    with pg.cursor() as cur:
        cur.execute("select forecast_calibration()")
        c = cur.fetchone()[0]
    h = c["historical"]
    assert h["cash_deals"] == 20 and h["cash_value_inr"] == 2_000_000
    assert sum(w["value_inr"] for w in h["cash_wins"]) == 2_000_000
    for ch in c["channels"].values():
        for k in ("p_qualified", "p_worked_given_qualified", "p_cash_given_worked"):
            assert 0 < ch[k] <= 1
        assert abs(ch["p_cash_given_worked"] + ch["p_inkind_given_worked"] - 1) < 1e-9
    assert c["last_winning_touch_day"] == -28
