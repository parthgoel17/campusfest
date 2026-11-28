"""Integrity and business-rule validation for the CampusFest sponsor database.

Writes every finding to data_quality_log (stage='validate') and returns them.
Severity: error = breaks a metric or join; warning = suspicious but metrics still defined;
info = notable fact worth surfacing (e.g. activity after the festival).
"""
from __future__ import annotations

import sqlite3
import sys

ENUMS = {
    ("sponsor_campaigns", "channel"): {"email", "linkedin", "introduction", "web_inbound"},
    ("interactions", "channel"): {"email", "linkedin", "introduction", "web_inbound"},
    ("interactions", "event_type"): {"outreach_sent", "delivered", "replied", "meeting_booked", "meeting_held",
                                     "opt_out", "introduction_received", "web_inbound"},
    ("qualification_history", "qualification_status"): {"unreviewed", "engaged", "qualified", "unqualified", "dormant"},
    ("opportunity_history", "stage"): {"prospecting", "contacted", "proposal_sent", "negotiating",
                                       "partner_confirmed", "lost", "withdrawn"},
    ("opportunities", "support_type"): {"cash", "in_kind"},
}

OUTCOMES = {  # event_type -> allowed outcomes (Field guide)
    "outreach_sent": {"sent"}, "delivered": {"delivered"},
    "replied": {"positive", "neutral", "not_interested", "wrong_contact"},
    "meeting_booked": {"scheduled"}, "meeting_held": {"attended"}, "opt_out": {"do_not_contact"},
    "introduction_received": {"introduced"}, "web_inbound": {"interest_submitted"},
}
ROOT_EVENTS = {"outreach_sent", "introduction_received", "web_inbound"}

FKS = [
    ("brands", "owner_id", "team", "owner_id"),
    ("sponsor_campaigns", "owner_id", "team", "owner_id"),
    ("contacts", "brand_id", "brands", "brand_id"),
    ("interactions", "brand_id", "brands", "brand_id"),
    ("interactions", "contact_id", "contacts", "contact_id"),
    ("interactions", "sponsor_campaign_id", "sponsor_campaigns", "sponsor_campaign_id"),
    ("qualification_history", "brand_id", "brands", "brand_id"),
    ("qualification_history", "sponsor_campaign_id", "sponsor_campaigns", "sponsor_campaign_id"),
    ("opportunities", "brand_id", "brands", "brand_id"),
    ("opportunities", "primary_contact_id", "contacts", "contact_id"),
    ("opportunities", "sponsor_campaign_id", "sponsor_campaigns", "sponsor_campaign_id"),
    ("opportunity_history", "opportunity_id", "opportunities", "opportunity_id"),
    ("opportunity_history", "owner_id", "team", "owner_id"),
    ("activations", "opportunity_id", "opportunities", "opportunity_id"),
    ("activations", "brand_id", "brands", "brand_id"),
]

PK = {"brands": "brand_id", "contacts": "contact_id", "interactions": "interaction_id",
      "qualification_history": "history_id", "opportunities": "opportunity_id",
      "opportunity_history": "history_id", "activations": "activation_id",
      "sponsor_campaigns": "sponsor_campaign_id"}


def run(db_path: str) -> list[dict]:
    con = sqlite3.connect(db_path)
    q = lambda sql, *a: con.execute(sql, a).fetchall()
    out: list[dict] = []

    def add(sev, table, check, rid, detail):
        out.append({"severity": sev, "table": table, "check": check, "record_id": rid, "detail": detail})

    # 1. Referential integrity
    for t, c, rt, rc in FKS:
        for (rid, val) in q(f"SELECT {PK[t]}, {c} FROM {t} WHERE {c} IS NOT NULL AND {c} NOT IN (SELECT {rc} FROM {rt})"):
            add("error", t, f"orphan_{c}", rid, f"{c}={val} not found in {rt}")

    # 2. Enumerations
    for (t, c), allowed in ENUMS.items():
        for (rid, val) in q(f"SELECT {PK.get(t, 'rowid')}, {c} FROM {t}"):
            if val not in allowed:
                add("error", t, f"invalid_{c}", rid, f"{val!r}")
    for (iid, et, oc) in q("SELECT interaction_id, event_type, outcome FROM interactions"):
        if et in OUTCOMES and oc not in OUTCOMES[et]:
            add("error", "interactions", "outcome_not_valid_for_event", iid, f"{et} -> {oc}")

    # 3. Interaction chains
    for (iid, et, origin) in q("SELECT interaction_id, event_type, origin_interaction_id FROM interactions"):
        if et in ROOT_EVENTS and origin is not None:
            add("warning", "interactions", "root_event_has_origin", iid, f"{et} origin={origin}")
        if et not in ROOT_EVENTS and origin is None:
            add("error", "interactions", "child_event_missing_origin", iid, et)
    for row in q("""SELECT c.interaction_id, c.occurred_at, r.occurred_at, c.attempt_id, r.attempt_id,
                           c.brand_id, r.brand_id, c.contact_id, r.contact_id, r.event_type
                    FROM interactions c JOIN interactions r ON r.interaction_id = c.origin_interaction_id"""):
        iid, ct, rt, ca, ra, cb, rb, cc, rc, ret = row
        if ct < rt:
            add("error", "interactions", "child_before_root", iid, f"{ct} < root {rt}")
        if ca != ra or cb != rb or cc != rc:
            add("error", "interactions", "child_root_mismatch", iid, "attempt/brand/contact differs from root")
        if ret not in ROOT_EVENTS:
            add("warning", "interactions", "origin_not_root_event", iid, ret)
    for (iid, o) in q("SELECT interaction_id, origin_interaction_id FROM interactions WHERE origin_interaction_id IS NOT NULL AND origin_interaction_id NOT IN (SELECT interaction_id FROM interactions)"):
        add("error", "interactions", "orphan_origin", iid, o)
    for (iid,) in q("SELECT i.interaction_id FROM interactions i JOIN contacts c USING(contact_id) WHERE i.brand_id <> c.brand_id"):
        add("error", "interactions", "contact_brand_mismatch", iid, "contact belongs to another brand")

    # 4. Opportunities & stage history
    for (oid,) in q("SELECT o.opportunity_id FROM opportunities o JOIN contacts c ON c.contact_id=o.primary_contact_id WHERE c.brand_id<>o.brand_id"):
        add("error", "opportunities", "primary_contact_other_brand", oid, "")
    for (hid,) in q("SELECT h.history_id FROM opportunity_history h JOIN opportunities o USING(opportunity_id) WHERE h.brand_id<>o.brand_id"):
        add("error", "opportunity_history", "brand_mismatch_with_opportunity", hid, "")
    for (hid, st, cv) in q("SELECT history_id, stage, confirmed_value_inr FROM opportunity_history"):
        if st == "partner_confirmed" and not (cv and cv > 0):
            add("error", "opportunity_history", "confirmed_without_value", hid, f"value={cv}")
        if st != "partner_confirmed" and cv not in (0, None):
            add("error", "opportunity_history", "value_outside_confirmed_stage", hid, f"{st} value={cv}")
    for (hid, pv) in q("SELECT history_id, proposed_value_inr FROM opportunity_history WHERE proposed_value_inr IS NULL OR proposed_value_inr < 0"):
        add("warning", "opportunity_history", "missing_or_negative_proposed_value", hid, str(pv))
    for (hid, eff, cr) in q("SELECT h.history_id, h.effective_at, o.created_at FROM opportunity_history h JOIN opportunities o USING(opportunity_id) WHERE h.effective_at < o.created_at"):
        add("warning", "opportunity_history", "version_before_opportunity_created", hid, f"{eff} < {cr}")
    for (oid,) in q("SELECT opportunity_id FROM opportunities WHERE opportunity_id NOT IN (SELECT opportunity_id FROM opportunity_history)"):
        add("warning", "opportunities", "opportunity_without_history", oid, "")
    order = ["prospecting", "contacted", "proposal_sent", "negotiating", "partner_confirmed"]
    hist = {}
    for (oid, st, eff) in q("SELECT opportunity_id, stage, effective_at FROM opportunity_history ORDER BY opportunity_id, effective_at"):
        hist.setdefault(oid, []).append(st)
    for oid, stages in hist.items():
        for a, b in zip(stages, stages[1:]):
            if a == "lost":
                add("warning", "opportunity_history", "activity_after_lost", oid, f"{a} -> {b}")
            if a in order and b in order and order.index(b) < order.index(a):
                add("warning", "opportunity_history", "stage_regression", oid, f"{a} -> {b}")
        if "withdrawn" in stages and "partner_confirmed" in stages:
            add("info", "opportunity_history", "confirmed_then_withdrawn", oid, " > ".join(stages))

    # 4b. Two versions of one entity at the same timestamp make "latest version" ambiguous
    for t, ent in [("opportunity_history", "opportunity_id"), ("qualification_history", "brand_id")]:
        for (eid, eff, n) in q(f"SELECT {ent}, effective_at, COUNT(*) FROM {t} GROUP BY {ent}, effective_at HAVING COUNT(*)>1"):
            add("warning", t, "tied_versions", eid, f"{n} versions at {eff}; latest resolved by history_id")

    # 5. Qualification timing
    for (hid, eff, cr) in q("SELECT h.history_id, h.effective_at, b.created_at FROM qualification_history h JOIN brands b USING(brand_id) WHERE h.effective_at < b.created_at"):
        add("warning", "qualification_history", "version_before_brand_created", hid, f"{eff} < {cr}")
    for (bid,) in q("SELECT brand_id FROM brands WHERE brand_id NOT IN (SELECT brand_id FROM qualification_history)"):
        add("warning", "brands", "brand_without_qualification_record", bid, "")

    # 6. Time window & festival
    (hs, he, es, ee) = q("SELECT history_start, history_end, event_starts_at, event_ends_at FROM event")[0]
    he_eod = he[:10] + "T23:59:59+05:30"
    for t, c in [("interactions", "occurred_at"), ("qualification_history", "effective_at"),
                 ("opportunity_history", "effective_at"), ("activations", "linked_at")]:
        for (rid, ts) in q(f"SELECT {PK[t]}, {c} FROM {t} WHERE {c} < ? OR {c} > ?", hs, he_eod):
            add("warning", t, "outside_history_window", rid, ts)
        n = q(f"SELECT COUNT(*) FROM {t} WHERE {c} >= ?", es)[0][0]
        if n:
            add("info", t, "records_on_or_after_festival_start", None, f"{n} rows on/after {es}")

    # 7. Activations should point at a confirmed partnership at link time
    for (aid, oid, la) in q("SELECT activation_id, opportunity_id, linked_at FROM activations"):
        st = q("SELECT stage FROM opportunity_history WHERE opportunity_id=? AND effective_at<=? ORDER BY effective_at DESC LIMIT 1", oid, la)
        if not st or st[0][0] != "partner_confirmed":
            add("warning", "activations", "activation_on_unconfirmed_opportunity", aid, f"stage at link={st[0][0] if st else None}")

    # 8. Targets
    for (eff, qg, cg) in q("SELECT effective_at, qualified_brands_goal, confirmed_partnerships_goal FROM targets"):
        if qg is None or cg is None or qg < 0 or cg < 0:
            add("error", "targets", "invalid_goal", eff, f"{qg},{cg}")

    con.execute("DELETE FROM data_quality_log WHERE stage='validate'")
    con.executemany("INSERT INTO data_quality_log(stage, table_name, check_name, severity, record_id, detail) VALUES ('validate',?,?,?,?,?)",
                    [(r["table"], r["check"], r["severity"], r["record_id"], r["detail"]) for r in out])
    con.commit()
    con.close()
    return out


if __name__ == "__main__":
    res = run(sys.argv[1] if len(sys.argv) > 1 else "build/campusfest.db")
    from collections import Counter
    print(Counter((r["severity"], r["check"]) for r in res) or "No findings")
    for r in res:
        print(f"[{r['severity']}] {r['table']}.{r['check']} {r['record_id'] or ''} {r['detail']}")
