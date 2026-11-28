"""As-of metrics for CampusFest sponsorship (Reference A and live data).

Every function takes an `as_of` date 'YYYY-MM-DD'. Per the source guidance, a selected date
means the END of that day in IST, so the cutoff is 'YYYY-MM-DDT23:59:59+05:30' and only
records with a timestamp <= cutoff are visible (no later outcome leaks into an earlier snapshot).
Histories are full-state versions: we take the latest version <= cutoff per entity and never sum
history rows.

All SQL is standard (CTEs + ROW_NUMBER) so it ports to Postgres with only placeholder changes.
"""
from __future__ import annotations

import sqlite3
from datetime import date, datetime, timedelta

OPEN_STAGES = ("prospecting", "contacted", "proposal_sent", "negotiating")
CLOSED_STAGES = ("partner_confirmed", "lost", "withdrawn")
STAGE_ORDER = ["prospecting", "contacted", "proposal_sent", "negotiating", "partner_confirmed"]
WARM_CHANNELS = ("introduction", "web_inbound")   # cold = email, linkedin
ROOT_EVENTS = ("outreach_sent", "introduction_received", "web_inbound")

# Alert thresholds = longest time any WON deal spent in the stage (see stage_durations()).
# A deal is "at risk" once it exceeds this. Recalibrate with stage_durations() on new data.
STAGE_MAX_DAYS = {"prospecting": 3, "contacted": 3, "proposal_sent": 5, "negotiating": 2}
QUALIFIED_TO_OPP_MAX_DAYS = 4
STALL_DAYS = 14                       # no stage movement for 2 weeks -> stalled
# Median days from entering a stage to confirmation among won deals (for "can it still close?")
REMAINING_DAYS_TO_CLOSE = {"prospecting": 10, "contacted": 8, "proposal_sent": 5, "negotiating": 2}

NOT_IN_SOURCE = {
    "cash_collected": "The source data has no payment or bank-receipt records; confirmed value is not cash received.",
    "costs": "The source data has no acquisition cost, spend or team-hours records.",
    "loss_reasons": "Opportunity history records that a deal was lost, but not why.",
    "package_or_tier": "Deals carry a value and cash/in-kind type, not a sponsorship package or deliverables.",
}


# ---------------------------------------------------------------- helpers
def connect(db_path: str) -> sqlite3.Connection:
    con = sqlite3.connect(db_path)
    con.row_factory = sqlite3.Row
    return con


def cutoff(as_of: str) -> str:
    datetime.strptime(as_of, "%Y-%m-%d")  # validate format
    return f"{as_of}T23:59:59+05:30"


def _rows(con, sql, params=()):
    return [dict(r) for r in con.execute(sql, params).fetchall()]


def _one(con, sql, params=()):
    r = con.execute(sql, params).fetchone()
    return dict(r) if r else None


def _days_between(a_iso: str, b_iso: str) -> float:
    fa = datetime.fromisoformat(a_iso)
    fb = datetime.fromisoformat(b_iso)
    return round((fb - fa).total_seconds() / 86400, 2)


def default_as_of(con) -> str:
    """Latest covered snapshot date (history_end) — the natural 'today' for historical data."""
    return con.execute("SELECT substr(history_end,1,10) FROM event").fetchone()[0]


LATEST_QUAL = """
latest_qual AS (
  SELECT * FROM (
    SELECT h.*, ROW_NUMBER() OVER (PARTITION BY brand_id ORDER BY effective_at DESC, history_id DESC) AS rn
    FROM qualification_history h WHERE h.effective_at <= :cut) WHERE rn = 1)"""

LATEST_OPP = """
latest_opp AS (
  SELECT * FROM (
    SELECT h.*, ROW_NUMBER() OVER (PARTITION BY opportunity_id ORDER BY effective_at DESC, history_id DESC) AS rn
    FROM opportunity_history h WHERE h.effective_at <= :cut) WHERE rn = 1),
opp_now AS (
  SELECT o.opportunity_id, o.opportunity_name, o.brand_id, o.sponsor_campaign_id, o.support_type,
         o.primary_contact_id, o.created_at, l.stage, l.proposed_value_inr, l.confirmed_value_inr,
         l.owner_id, l.effective_at AS stage_since
  FROM opportunities o JOIN latest_opp l USING (opportunity_id)
  WHERE o.created_at <= :cut)"""


# ---------------------------------------------------------------- targets
def targets_as_of(con, as_of: str) -> dict | None:
    return _one(con, """SELECT target_version, effective_at, qualified_brands_goal, confirmed_partnerships_goal
                        FROM targets WHERE effective_at <= ? ORDER BY effective_at DESC LIMIT 1""", (cutoff(as_of),))


# ---------------------------------------------------------------- headline KPIs
def headline_kpis(con, as_of: str) -> dict:
    p = {"cut": cutoff(as_of)}
    r = _one(con, f"""
    WITH {LATEST_QUAL}, {LATEST_OPP},
    ints AS (SELECT * FROM interactions WHERE occurred_at <= :cut)
    SELECT
      (SELECT COUNT(*) FROM brands WHERE created_at <= :cut)                                         AS brands_in_research,
      (SELECT COUNT(*) FROM ints WHERE event_type IN {ROOT_EVENTS})                                  AS outreach_attempts,
      (SELECT COUNT(DISTINCT brand_id) FROM ints WHERE event_type IN {ROOT_EVENTS})                  AS brands_contacted,
      (SELECT COUNT(DISTINCT brand_id) FROM ints WHERE event_type = 'replied')                       AS brands_replied,
      (SELECT COUNT(DISTINCT brand_id) FROM ints WHERE event_type = 'replied' AND outcome='positive') AS brands_positive_reply,
      (SELECT COUNT(DISTINCT brand_id) FROM ints WHERE event_type = 'web_inbound')                   AS brands_inbound,
      (SELECT COUNT(DISTINCT brand_id) FROM ints WHERE event_type = 'meeting_held')                  AS brands_meeting_held,
      (SELECT COUNT(*) FROM latest_qual WHERE qualification_status = 'qualified')                    AS qualified_brands,
      (SELECT COUNT(*) FROM opp_now)                                                                 AS opportunities_created,
      (SELECT COUNT(DISTINCT opportunity_id) FROM opportunity_history
         WHERE effective_at <= :cut AND stage IN ('proposal_sent','negotiating','partner_confirmed')) AS opportunities_reached_proposal,
      (SELECT COUNT(*) FROM opp_now WHERE stage IN {OPEN_STAGES})                                    AS open_opportunities,
      (SELECT COALESCE(SUM(proposed_value_inr),0) FROM opp_now WHERE stage IN {OPEN_STAGES})         AS open_pipeline_value_inr,
      (SELECT COUNT(*) FROM opp_now WHERE stage = 'partner_confirmed')                               AS confirmed_partnerships,
      (SELECT COUNT(*) FROM opp_now WHERE stage = 'partner_confirmed' AND support_type='cash')       AS confirmed_cash_partnerships,
      (SELECT COALESCE(SUM(confirmed_value_inr),0) FROM opp_now WHERE stage='partner_confirmed')     AS confirmed_value_inr,
      (SELECT COALESCE(SUM(confirmed_value_inr),0) FROM opp_now WHERE stage='partner_confirmed' AND support_type='cash')    AS confirmed_cash_value_inr,
      (SELECT COALESCE(SUM(confirmed_value_inr),0) FROM opp_now WHERE stage='partner_confirmed' AND support_type='in_kind') AS confirmed_in_kind_value_inr,
      (SELECT COUNT(*) FROM opp_now WHERE stage = 'lost')                                            AS lost_opportunities,
      (SELECT COUNT(*) FROM opp_now WHERE stage = 'withdrawn')                                       AS withdrawn_opportunities
    """, p)
    t = targets_as_of(con, as_of)
    r["as_of"] = as_of
    r["target_version"] = t["target_version"] if t else None
    r["qualified_brands_goal"] = t["qualified_brands_goal"] if t else None
    r["confirmed_partnerships_goal"] = t["confirmed_partnerships_goal"] if t else None
    r["qualified_brands_vs_goal"] = (r["qualified_brands"] - t["qualified_brands_goal"]) if t else None
    r["confirmed_partnerships_vs_goal"] = (r["confirmed_partnerships"] - t["confirmed_partnerships_goal"]) if t else None
    closed = r["confirmed_partnerships"] + r["lost_opportunities"] + r["withdrawn_opportunities"]
    r["win_rate_closed"] = round(r["confirmed_partnerships"] / closed, 4) if closed else None
    r["cash_collected_inr"] = None
    r["cash_collected_note"] = NOT_IN_SOURCE["cash_collected"]
    return r


# ---------------------------------------------------------------- funnel
def funnel(con, as_of: str) -> list[dict]:
    k = headline_kpis(con, as_of)
    stages = [
        ("Brands in research", k["brands_in_research"], "brands"),
        ("Brands contacted", k["brands_contacted"], "brands"),
        ("Brands replied / inbound", None, "brands"),
        ("Brands with meeting held", k["brands_meeting_held"], "brands"),
        ("Qualified brands", k["qualified_brands"], "brands"),
        ("Opportunities created", k["opportunities_created"], "opportunities"),
        ("Reached proposal", k["opportunities_reached_proposal"], "opportunities"),
        ("Confirmed partnerships", k["confirmed_partnerships"], "opportunities"),
        ("Confirmed cash partnerships", k["confirmed_cash_partnerships"], "opportunities"),
        ("Cash collected", None, "not in source"),
    ]
    engaged = _one(con, """SELECT COUNT(DISTINCT brand_id) n FROM interactions
                           WHERE occurred_at <= ? AND event_type IN ('replied','web_inbound')""", (cutoff(as_of),))["n"]
    stages[2] = ("Brands replied / inbound", engaged, "brands")
    out, prev = [], None
    for name, n, unit in stages:
        conv = round(n / prev, 4) if (n is not None and prev) else None
        out.append({"stage": name, "count": n, "unit": unit, "conversion_from_previous": conv})
        prev = n if n is not None else prev
    out[-1]["note"] = NOT_IN_SOURCE["cash_collected"]
    return out


# ---------------------------------------------------------------- campaigns
def campaign_performance(con, as_of: str) -> list[dict]:
    """Per acquisition campaign. Attribution: outreach metrics use the interaction's campaign;
    qualified brands use the source campaign of each brand's latest qualification version;
    opportunities use the originating campaign fixed at creation. Brands can appear under
    several campaigns, so brand counts do not sum to the total."""
    p = {"cut": cutoff(as_of)}
    rows = _rows(con, f"""
    WITH {LATEST_QUAL}, {LATEST_OPP},
    ints AS (SELECT * FROM interactions WHERE occurred_at <= :cut),
    roots AS (SELECT i.*, ROW_NUMBER() OVER (PARTITION BY sponsor_campaign_id, contact_id ORDER BY occurred_at, interaction_id) AS attempt_no
              FROM ints i WHERE event_type IN {ROOT_EVENTS})
    SELECT c.sponsor_campaign_id, c.campaign_name, c.channel,
      CASE WHEN c.channel IN {WARM_CHANNELS} THEN 'warm' ELSE 'cold' END AS channel_group,
      t.owner_name AS campaign_owner,
      (SELECT COUNT(*) FROM roots r WHERE r.sponsor_campaign_id=c.sponsor_campaign_id) AS outreach_attempts,
      (SELECT COUNT(*) FROM roots r WHERE r.sponsor_campaign_id=c.sponsor_campaign_id AND attempt_no>1) AS follow_up_attempts,
      (SELECT COUNT(DISTINCT brand_id) FROM ints i WHERE i.sponsor_campaign_id=c.sponsor_campaign_id) AS brands_touched,
      (SELECT COUNT(*) FROM ints i WHERE i.sponsor_campaign_id=c.sponsor_campaign_id AND event_type='replied') AS replies,
      (SELECT COUNT(*) FROM ints i WHERE i.sponsor_campaign_id=c.sponsor_campaign_id AND event_type='replied' AND outcome='positive') AS positive_replies,
      (SELECT COUNT(*) FROM ints i WHERE i.sponsor_campaign_id=c.sponsor_campaign_id AND event_type='opt_out') AS opt_outs,
      (SELECT COUNT(DISTINCT brand_id) FROM ints i WHERE i.sponsor_campaign_id=c.sponsor_campaign_id AND event_type='meeting_held') AS brands_meeting_held,
      (SELECT COUNT(*) FROM latest_qual q WHERE q.sponsor_campaign_id=c.sponsor_campaign_id AND q.qualification_status='qualified') AS qualified_brands,
      (SELECT COUNT(*) FROM opp_now o WHERE o.sponsor_campaign_id=c.sponsor_campaign_id) AS opportunities,
      (SELECT COUNT(*) FROM opp_now o WHERE o.sponsor_campaign_id=c.sponsor_campaign_id AND stage IN {OPEN_STAGES}) AS open_opportunities,
      (SELECT COUNT(*) FROM opp_now o WHERE o.sponsor_campaign_id=c.sponsor_campaign_id AND stage='partner_confirmed') AS confirmed,
      (SELECT COUNT(*) FROM opp_now o WHERE o.sponsor_campaign_id=c.sponsor_campaign_id AND stage='partner_confirmed' AND support_type='cash') AS confirmed_cash,
      (SELECT COALESCE(SUM(confirmed_value_inr),0) FROM opp_now o WHERE o.sponsor_campaign_id=c.sponsor_campaign_id AND stage='partner_confirmed' AND support_type='cash') AS confirmed_cash_value_inr,
      (SELECT COALESCE(SUM(confirmed_value_inr),0) FROM opp_now o WHERE o.sponsor_campaign_id=c.sponsor_campaign_id AND stage='partner_confirmed') AS confirmed_value_inr,
      (SELECT COUNT(*) FROM opp_now o WHERE o.sponsor_campaign_id=c.sponsor_campaign_id AND stage IN ('lost','withdrawn')) AS lost_or_withdrawn,
      (SELECT COALESCE(SUM(proposed_value_inr),0) FROM opp_now o WHERE o.sponsor_campaign_id=c.sponsor_campaign_id AND stage IN {OPEN_STAGES}) AS open_pipeline_value_inr
    FROM sponsor_campaigns c LEFT JOIN team t ON t.owner_id = c.owner_id
    WHERE c.created_at <= :cut
    ORDER BY c.sponsor_campaign_id""", p)
    for r in rows:
        r["reply_rate"] = round(r["replies"] / r["outreach_attempts"], 4) if r["outreach_attempts"] else None
        closed = r["confirmed"] + r["lost_or_withdrawn"]
        r["win_rate_closed"] = round(r["confirmed"] / closed, 4) if closed else None
        r["opportunity_to_confirmed"] = round(r["confirmed"] / r["opportunities"], 4) if r["opportunities"] else None
    return rows


def follow_up_effect(con, as_of: str) -> list[dict]:
    """Reply / positive / meeting rate by attempt number per campaign (attempt n to the same contact)."""
    return _rows(con, f"""
    WITH ints AS (SELECT * FROM interactions WHERE occurred_at <= :cut),
    roots AS (SELECT i.*, ROW_NUMBER() OVER (PARTITION BY sponsor_campaign_id, contact_id ORDER BY occurred_at, interaction_id) AS attempt_no
              FROM ints i WHERE event_type IN {ROOT_EVENTS})
    SELECT r.sponsor_campaign_id, r.attempt_no, COUNT(*) AS attempts,
      ROUND(AVG(EXISTS(SELECT 1 FROM ints c WHERE c.origin_interaction_id=r.interaction_id AND c.event_type='replied')),4) AS reply_rate,
      ROUND(AVG(EXISTS(SELECT 1 FROM ints c WHERE c.origin_interaction_id=r.interaction_id AND c.event_type='replied' AND c.outcome='positive')),4) AS positive_rate,
      ROUND(AVG(EXISTS(SELECT 1 FROM ints c WHERE c.origin_interaction_id=r.interaction_id AND c.event_type='meeting_held')),4) AS meeting_rate
    FROM roots r GROUP BY r.sponsor_campaign_id, r.attempt_no ORDER BY 1,2""", {"cut": cutoff(as_of)})


# ---------------------------------------------------------------- pipeline health
def pipeline(con, as_of: str, festival_start: str | None = None) -> list[dict]:
    """Every opportunity with current stage, ageing and an alert state:
    on_track / at_risk (stage time > longest seen in a won deal) / stalled (brand dormant or
    unqualified, no movement for STALL_DAYS, or cannot close before the festival)."""
    cut = cutoff(as_of)
    fest = festival_start or con.execute("SELECT event_starts_at FROM event").fetchone()[0]
    rows = _rows(con, f"""WITH {LATEST_QUAL}, {LATEST_OPP}
      SELECT o.*, b.brand_name, b.industry, t.owner_name, c.campaign_name, c.channel,
             q.qualification_status AS brand_qualification
      FROM opp_now o JOIN brands b USING(brand_id)
      LEFT JOIN team t ON t.owner_id=o.owner_id
      LEFT JOIN sponsor_campaigns c ON c.sponsor_campaign_id=o.sponsor_campaign_id
      LEFT JOIN latest_qual q ON q.brand_id=o.brand_id
      ORDER BY o.opportunity_id""", {"cut": cut})
    days_to_fest = _days_between(cut, fest)
    for r in rows:
        r["channel_group"] = "warm" if r["channel"] in WARM_CHANNELS else "cold"
        r["days_in_stage"] = _days_between(r["stage_since"], cut)
        if r["stage"] not in OPEN_STAGES:
            r["alert"] = "closed"
            r["alert_reasons"] = []
            continue
        reasons = []
        if r["brand_qualification"] in ("dormant", "unqualified"):
            reasons.append(f"brand is {r['brand_qualification']}")
        if r["days_in_stage"] >= STALL_DAYS:
            reasons.append(f"no stage movement for {int(r['days_in_stage'])} days")
        if days_to_fest < REMAINING_DAYS_TO_CLOSE[r["stage"]]:
            reasons.append(f"typical time to close from {r['stage']} ({REMAINING_DAYS_TO_CLOSE[r['stage']]}d) exceeds days left ({max(days_to_fest,0):.0f}d)")
        if reasons:
            r["alert"] = "stalled"
        elif r["days_in_stage"] > STAGE_MAX_DAYS[r["stage"]]:
            r["alert"] = "at_risk"
            reasons.append(f"{r['days_in_stage']:.0f} days in {r['stage']} vs max {STAGE_MAX_DAYS[r['stage']]} for won deals")
        else:
            r["alert"] = "on_track"
        r["alert_reasons"] = reasons
    return rows


def unworked_qualified_brands(con, as_of: str) -> list[dict]:
    """Brands whose latest status is qualified but which have no opportunity yet."""
    cut = cutoff(as_of)
    rows = _rows(con, f"""WITH {LATEST_QUAL},
      first_qual AS (SELECT brand_id, MIN(effective_at) AS qualified_at FROM qualification_history
                     WHERE qualification_status='qualified' AND effective_at <= :cut GROUP BY brand_id)
      SELECT q.brand_id, b.brand_name, b.industry, q.sponsor_campaign_id, c.campaign_name, c.channel,
             t.owner_name AS brand_owner, f.qualified_at
      FROM latest_qual q JOIN brands b USING(brand_id) JOIN first_qual f USING(brand_id)
      LEFT JOIN sponsor_campaigns c ON c.sponsor_campaign_id=q.sponsor_campaign_id
      LEFT JOIN team t ON t.owner_id=b.owner_id
      WHERE q.qualification_status='qualified'
        AND q.brand_id NOT IN (SELECT brand_id FROM opportunities WHERE created_at <= :cut)
      ORDER BY f.qualified_at""", {"cut": cut})
    for r in rows:
        r["channel_group"] = "warm" if r["channel"] in WARM_CHANNELS else "cold"
        r["days_since_qualified"] = _days_between(r["qualified_at"], cut)
        r["overdue"] = r["days_since_qualified"] > QUALIFIED_TO_OPP_MAX_DAYS
    return rows


def stage_durations(con, as_of: str) -> list[dict]:
    """Days between first entry into consecutive stages, for deals that ever reached confirmation."""
    cut = cutoff(as_of)
    firsts = _rows(con, """SELECT opportunity_id, stage, MIN(effective_at) AS t FROM opportunity_history
                           WHERE effective_at <= ? GROUP BY opportunity_id, stage""", (cut,))
    by = {}
    for r in firsts:
        by.setdefault(r["opportunity_id"], {})[r["stage"]] = r["t"]
    won = {k: v for k, v in by.items() if "partner_confirmed" in v}
    out = []
    for a, b in zip(STAGE_ORDER, STAGE_ORDER[1:]):
        d = sorted(_days_between(v[a], v[b]) for v in won.values() if a in v and b in v)
        if d:
            out.append({"from": a, "to": b, "won_deals": len(d), "min_days": d[0],
                        "median_days": d[len(d) // 2] if len(d) % 2 else (d[len(d)//2 - 1] + d[len(d)//2]) / 2,
                        "max_days": d[-1]})
    return out


# ---------------------------------------------------------------- breakdowns
def breakdown(con, as_of: str, by: str) -> list[dict]:
    """Opportunity outcomes by 'owner', 'industry' or 'channel_group'."""
    col = {"owner": "t.owner_name", "industry": "b.industry",
           "channel_group": f"CASE WHEN c.channel IN {WARM_CHANNELS} THEN 'warm' ELSE 'cold' END"}[by]
    return _rows(con, f"""WITH {LATEST_OPP}
      SELECT {col} AS {by}, COUNT(*) AS opportunities,
        SUM(stage='partner_confirmed') AS confirmed,
        SUM(stage IN {OPEN_STAGES}) AS open,
        SUM(stage IN ('lost','withdrawn')) AS lost_or_withdrawn,
        SUM(CASE WHEN stage='partner_confirmed' THEN confirmed_value_inr ELSE 0 END) AS confirmed_value_inr,
        SUM(CASE WHEN stage='partner_confirmed' AND support_type='cash' THEN confirmed_value_inr ELSE 0 END) AS confirmed_cash_value_inr
      FROM opp_now o JOIN brands b USING(brand_id)
      LEFT JOIN team t ON t.owner_id=o.owner_id
      LEFT JOIN sponsor_campaigns c ON c.sponsor_campaign_id=o.sponsor_campaign_id
      GROUP BY 1 ORDER BY confirmed_value_inr DESC""", {"cut": cutoff(as_of)})


def timeseries(con, start: str, end: str, step_days: int = 7) -> list[dict]:
    """Qualified brands and confirmed partnerships vs the target in force, at each snapshot."""
    d, e, out = date.fromisoformat(start), date.fromisoformat(end), []
    while d <= e:
        k = headline_kpis(con, d.isoformat())
        out.append({k2: k[k2] for k2 in ("as_of", "qualified_brands", "qualified_brands_goal", "confirmed_partnerships",
                                          "confirmed_partnerships_goal", "confirmed_cash_value_inr", "open_pipeline_value_inr")})
        d += timedelta(days=step_days)
    return out


def data_coverage() -> dict:
    """What the source data can and cannot answer (used by the copilot to refuse honestly)."""
    return {"not_in_source": NOT_IN_SOURCE,
            "available": ["brands", "contacts", "acquisition campaigns", "outreach and responses",
                          "brand qualification history", "opportunities and stage history with proposed/confirmed value",
                          "cash vs in-kind type", "targets over time", "sponsor-to-attendee-campaign activations"]}
