"""Parity: every Postgres metric function must equal the Phase 1 Python reference.

Runs only when CAMPUSFEST_PG_DSN is set (a database loaded with db/001..004).
Compared on every 3rd day of the campaign, plus key dates, so as-of logic is exercised
across target changes, the Cobalt withdrawal and post-festival records.
"""
import json
import os
import sys
from datetime import date, timedelta
from decimal import Decimal
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "pipeline"))
import ingest, metrics as m  # noqa: E402

DSN = os.environ.get("CAMPUSFEST_PG_DSN")
pytestmark = pytest.mark.skipif(not DSN, reason="CAMPUSFEST_PG_DSN not set")

DATES = sorted({(date(2025, 1, 14) + timedelta(days=3 * i)).isoformat() for i in range(34)}
               | {"2025-02-25", "2025-03-14", "2025-03-15", "2025-03-20", "2025-04-11", "2025-04-12", "2025-04-20"})


@pytest.fixture(scope="module")
def py(tmp_path_factory):
    p = tmp_path_factory.mktemp("ref") / "ref.db"
    ingest.build(ROOT / "data" / "raw" / "Sponsor_Dataset.xlsx", p)
    return m.connect(str(p))


@pytest.fixture(scope="module")
def pg():
    import psycopg
    with psycopg.connect(DSN) as c:
        yield c


def call(pg, fn, *args):
    ph = ",".join(["%s"] * len(args))
    return pg.execute(f"SELECT {fn}({ph})", args).fetchone()[0]


def norm(v):
    if isinstance(v, Decimal):
        v = float(v)
    if isinstance(v, float):
        return round(v, 4)
    return v


def eq(x, y):
    x, y = norm(x), norm(y)
    if isinstance(x, float) or isinstance(y, float):
        # Python float rounding vs exact numeric rounding can differ by one unit at the 4th decimal
        return x is not None and y is not None and abs(float(x) - float(y)) <= 1.01e-4
    return x == y


def same(a: dict, b: dict, keys):
    diffs = {k: (a.get(k), b.get(k)) for k in keys if not eq(a.get(k), b.get(k))}
    assert not diffs, diffs


KPI_KEYS = ["brands_in_research", "outreach_attempts", "brands_contacted", "brands_replied", "brands_positive_reply",
            "brands_inbound", "brands_meeting_held", "qualified_brands", "opportunities_created",
            "opportunities_reached_proposal", "open_opportunities", "open_pipeline_value_inr", "confirmed_partnerships",
            "confirmed_cash_partnerships", "confirmed_value_inr", "confirmed_cash_value_inr", "confirmed_in_kind_value_inr",
            "lost_opportunities", "withdrawn_opportunities", "target_version", "qualified_brands_goal",
            "confirmed_partnerships_goal", "qualified_brands_vs_goal", "confirmed_partnerships_vs_goal",
            "win_rate_closed", "cash_collected_inr"]


@pytest.mark.parametrize("d", DATES)
def test_kpis(py, pg, d):
    same(m.headline_kpis(py, d), call(pg, "kpis", d), KPI_KEYS)


@pytest.mark.parametrize("d", DATES)
def test_funnel(py, pg, d):
    a, b = m.funnel(py, d), call(pg, "funnel", d)
    assert [(x["stage"], x["count"], norm(x["conversion_from_previous"])) for x in a] == \
           [(x["stage"], x["count"], norm(x["conversion_from_previous"])) for x in b]


@pytest.mark.parametrize("d", DATES)
def test_campaigns(py, pg, d):
    a = {r["sponsor_campaign_id"]: r for r in m.campaign_performance(py, d)}
    b = {r["sponsor_campaign_id"]: r for r in call(pg, "campaign_performance", d)}
    assert a.keys() == b.keys()
    keys = [k for k in next(iter(a.values()), {}) if k not in ("campaign_owner",)]
    for cid in a:
        same(a[cid], b[cid], keys)


@pytest.mark.parametrize("d", DATES)
def test_follow_ups(py, pg, d):
    a = [(r["sponsor_campaign_id"], r["attempt_no"], r["attempts"], norm(r["reply_rate"]), norm(r["positive_rate"]), norm(r["meeting_rate"]))
         for r in m.follow_up_effect(py, d)]
    b = [(r["sponsor_campaign_id"], r["attempt_no"], r["attempts"], norm(r["reply_rate"]), norm(r["positive_rate"]), norm(r["meeting_rate"]))
         for r in call(pg, "follow_up_effect", d)]
    assert a == b


@pytest.mark.parametrize("d", DATES)
def test_pipeline_alerts(py, pg, d):
    a = {r["opportunity_id"]: r for r in m.pipeline(py, d)}
    b = {r["opportunity_id"]: r for r in call(pg, "pipeline", d)}
    assert a.keys() == b.keys()
    for oid in a:
        assert (a[oid]["stage"], a[oid]["alert"], norm(a[oid]["days_in_stage"]), len(a[oid]["alert_reasons"])) == \
               (b[oid]["stage"], b[oid]["alert"], norm(b[oid]["days_in_stage"]), len(b[oid]["alert_reasons"])), oid


@pytest.mark.parametrize("d", DATES)
def test_unworked(py, pg, d):
    a = [(r["brand_id"], r["channel_group"], norm(r["days_since_qualified"]), r["overdue"]) for r in m.unworked_qualified_brands(py, d)]
    b = sorted([(r["brand_id"], r["channel_group"], norm(r["days_since_qualified"]), r["overdue"]) for r in call(pg, "unworked_qualified", d)],
               key=lambda x: [r[0] for r in a].index(x[0]) if x[0] in [r[0] for r in a] else 999)
    assert sorted(a) == sorted(b)


@pytest.mark.parametrize("d", ["2025-03-01", "2025-04-20"])
def test_stage_durations(py, pg, d):
    a = [(r["from"], r["to"], r["won_deals"], norm(r["min_days"]), norm(r["median_days"]), norm(r["max_days"])) for r in m.stage_durations(py, d)]
    b = [(r["from"], r["to"], r["won_deals"], norm(r["min_days"]), norm(r["median_days"]), norm(r["max_days"])) for r in call(pg, "stage_durations", d)]
    assert a == b


@pytest.mark.parametrize("dim", ["owner", "industry", "channel_group"])
def test_breakdowns(py, pg, dim):
    a = {r[dim]: r for r in m.breakdown(py, "2025-04-20", dim)}
    b = {r["key"]: r for r in call(pg, "breakdown", "2025-04-20", dim)}
    assert a.keys() == b.keys()
    for k in a:
        same(a[k], b[k], ["opportunities", "confirmed", "open", "lost_or_withdrawn", "confirmed_value_inr", "confirmed_cash_value_inr"])


def test_write_functions_and_reset(pg):
    """Writes append versions, move metrics, refuse invalid input, and reset restores Reference A."""
    import psycopg
    base = call(pg, "kpis", "2025-04-20")
    try:
        r = call(pg, "app_set_opportunity_stage", "O027", "partner_confirmed", "2025-04-05")
        k = call(pg, "kpis", "2025-04-20")
        assert k["confirmed_partnerships"] == base["confirmed_partnerships"] + 1
        assert r["to_stage"] == "partner_confirmed"
        t = call(pg, "app_create_task", "Follow up", None, "T01", "2025-04-08", "high", "opportunity", "O027", "copilot", "test")
        assert t["origin"] == "copilot"
        pipe = {x["opportunity_id"]: x for x in call(pg, "pipeline", "2025-04-06")}
        assert pipe["O027"]["open_tasks"] == 1
        inv = call(pg, "app_create_invoice", "O027", 50000, "2025-04-06", "2025-04-10")
        call(pg, "app_record_payment", inv["invoice_id"], 50000, "2025-04-09")
        cs = call(pg, "cash_summary", "2025-04-11")
        assert cs["collected_before_festival_inr"] == 50000 and call(pg, "kpis", "2025-04-11")["cash_collected_inr"] == 50000
        assert call(pg, "kpis", "2025-04-08")["cash_collected_inr"] is None  # payment on 9 Apr not visible on 8 Apr
        with pytest.raises(psycopg.errors.RaiseException):
            with pg.transaction():
                call(pg, "app_record_payment", inv["invoice_id"], 1, "2025-04-10")  # overpayment refused
        with pytest.raises(psycopg.errors.RaiseException):
            with pg.transaction():
                call(pg, "app_create_invoice", "O030", 1000, "2025-04-06", "2025-04-10")  # not confirmed
    finally:
        call(pg, "app_reset_to_source")
        pg.commit()
    after = call(pg, "kpis", "2025-04-20")
    same(base, after, KPI_KEYS)
