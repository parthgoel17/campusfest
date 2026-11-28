"""Ingest the CampusFest sponsor source pack into a clean SQLite database.

Accepts either the Google-Sheets .xlsx export or a folder of the source-pack CSVs
(names as in the Field guide, e.g. brands.csv). Rules applied, all from the Read-me:
  * Exact repeated rows with the same stable ID are import retries -> kept once.
  * Same ID with a *different* payload is a conflict -> first row kept, conflict logged.
  * Timestamps are IST; stored as ISO text 'YYYY-MM-DDTHH:MM:SS+05:30' so that
    string comparison == time comparison (portable to Postgres timestamptz).
  * Denormalised display names are checked against their dimension tables, then dropped
    from fact tables (IDs are the join keys; names can repeat).
"""
from __future__ import annotations

import sqlite3
import sys
from pathlib import Path

import pandas as pd

IST = "+05:30"

# sheet name in xlsx  ->  (csv name in source pack, target table, primary key)
SOURCES = {
    "Event": ("event.csv", "event", None),
    "Targets": ("targets.csv", "targets", "effective_at"),
    "Brands": ("brands.csv", "brands", "brand_id"),
    "Sponsor contacts": ("contacts.csv", "contacts", "contact_id"),
    "Sponsor campaigns": ("sponsor_campaigns.csv", "sponsor_campaigns", "sponsor_campaign_id"),
    "Sponsor interactions": ("sponsor_interactions.csv", "interactions", "interaction_id"),
    "Brand qualification": ("brand_qualification_history.csv", "qualification_history", "history_id"),
    "Partner opportunities": ("opportunities.csv", "opportunities", "opportunity_id"),
    "Opportunity history": ("opportunity_history.csv", "opportunity_history", "history_id"),
    "Sponsor activations": ("sponsor_activations.csv", "activations", "activation_id"),
}

DATETIME_COLS = {
    "history_start", "history_end", "event_starts_at", "event_ends_at", "effective_at",
    "created_at", "planned_start_at", "planned_end_at", "occurred_at", "linked_at",
}

# Columns kept per table (display names dropped from facts after consistency checks).
KEEP = {
    "event": ["event_name", "history_start", "history_end", "event_starts_at", "event_ends_at",
              "timezone", "currency", "fictional"],
    "targets": ["effective_at", "target_version", "qualified_brands_goal", "confirmed_partnerships_goal"],
    "brands": ["brand_id", "brand_name", "industry", "owner_id", "created_at"],
    "contacts": ["contact_id", "contact_name", "job_title", "brand_id", "created_at"],
    "sponsor_campaigns": ["sponsor_campaign_id", "campaign_name", "channel", "objective", "audience",
                          "owner_id", "planned_start_at", "planned_end_at", "created_at"],
    "interactions": ["interaction_id", "attempt_id", "origin_interaction_id", "brand_id", "contact_id",
                     "sponsor_campaign_id", "owner_id", "channel", "event_type", "outcome", "summary",
                     "occurred_at"],
    "qualification_history": ["history_id", "brand_id", "qualification_status", "reason",
                              "sponsor_campaign_id", "effective_at"],
    "opportunities": ["opportunity_id", "opportunity_name", "brand_id", "primary_contact_id",
                      "sponsor_campaign_id", "support_type", "created_at"],
    "opportunity_history": ["history_id", "opportunity_id", "brand_id", "owner_id", "stage",
                            "proposed_value_inr", "confirmed_value_inr", "effective_at"],
    "activations": ["activation_id", "brand_id", "opportunity_id", "attendee_campaign_id",
                    "attendee_campaign_name", "activation_note", "linked_at"],
}

# (fact table, name column, dimension table, id column, dimension name column)
NAME_CHECKS = [
    ("Sponsor contacts", "brand_name", "Brands", "brand_id", "brand_name"),
    ("Sponsor interactions", "brand_name", "Brands", "brand_id", "brand_name"),
    ("Sponsor interactions", "contact_name", "Sponsor contacts", "contact_id", "contact_name"),
    ("Sponsor interactions", "campaign_name", "Sponsor campaigns", "sponsor_campaign_id", "campaign_name"),
    ("Brand qualification", "brand_name", "Brands", "brand_id", "brand_name"),
    ("Brand qualification", "source_campaign_name", "Sponsor campaigns", "sponsor_campaign_id", "campaign_name"),
    ("Partner opportunities", "brand_name", "Brands", "brand_id", "brand_name"),
    ("Partner opportunities", "originating_campaign_name", "Sponsor campaigns", "sponsor_campaign_id", "campaign_name"),
    ("Opportunity history", "brand_name", "Brands", "brand_id", "brand_name"),
    ("Opportunity history", "opportunity_name", "Partner opportunities", "opportunity_id", "opportunity_name"),
    ("Sponsor activations", "brand_name", "Brands", "brand_id", "brand_name"),
    ("Sponsor activations", "opportunity_name", "Partner opportunities", "opportunity_id", "opportunity_name"),
]


def to_iso(series: pd.Series) -> pd.Series:
    """Any date/datetime/ISO-text -> 'YYYY-MM-DDTHH:MM:SS+05:30' (IST wall clock)."""
    s = pd.to_datetime(series.astype("string").str.replace(r"\+05:30$", "", regex=True), errors="coerce")
    out = s.dt.strftime("%Y-%m-%dT%H:%M:%S") + IST
    return out.where(s.notna(), None)


def read_source(src: Path) -> dict[str, pd.DataFrame]:
    if src.is_dir():
        frames = {}
        for sheet, (csv, _, _) in SOURCES.items():
            p = src / csv
            if not p.exists():
                raise FileNotFoundError(f"Missing source file {p}")
            frames[sheet] = pd.read_csv(p, dtype=str, keep_default_na=False, na_values=[""])
        return frames
    xl = pd.read_excel(src, sheet_name=None)
    missing = [s for s in SOURCES if s not in xl]
    if missing:
        raise ValueError(f"Workbook missing sheets: {missing}")
    return {s: xl[s] for s in SOURCES}


def dedupe(df: pd.DataFrame, key: str | None, table: str, log: list[dict]) -> pd.DataFrame:
    n0 = len(df)
    df = df.drop_duplicates()
    exact = n0 - len(df)
    conflicts = 0
    if key:
        dup_mask = df[key].duplicated(keep=False)
        conflicts = int(df.loc[dup_mask, key].nunique())
        if conflicts:
            for k in df.loc[dup_mask, key].unique():
                log.append({"table": table, "check": "same_id_different_payload", "severity": "error",
                            "record_id": str(k), "detail": "Kept first occurrence; payloads differ"})
            df = df.drop_duplicates(subset=[key], keep="first")
    log.append({"table": table, "check": "import_retry_dedup", "severity": "info",
                "record_id": None,
                "detail": f"raw={n0} exact_duplicates_removed={exact} id_conflicts={conflicts} kept={len(df)}"})
    return df


def build(src: str | Path, db_path: str | Path) -> dict:
    src, db_path = Path(src), Path(db_path)
    raw = read_source(src)
    log: list[dict] = []

    # Name-consistency checks before display names are dropped.
    for fact, ncol, dim, idcol, dcol in NAME_CHECKS:
        f, d = raw[fact], raw[dim].drop_duplicates(subset=[idcol])
        m = f[[idcol, ncol]].dropna().rename(columns={ncol: "_fact"}).merge(
            d[[idcol, dcol]].rename(columns={dcol: "_dim"}), on=idcol, how="left")
        bad = m[m["_fact"] != m["_dim"]]
        for _, r in bad.drop_duplicates(subset=[idcol]).iterrows():
            log.append({"table": SOURCES[fact][1], "check": f"name_mismatch:{ncol}", "severity": "warning",
                        "record_id": str(r[idcol]), "detail": f"{r['_fact']!r} vs dimension {r['_dim']!r}"})

    # Team dictionary from every owner_id/owner_name pair seen anywhere.
    pairs = pd.concat([raw[s][["owner_id", "owner_name"]] for s in raw if {"owner_id", "owner_name"} <= set(raw[s].columns)])
    team = pairs.dropna().drop_duplicates().sort_values("owner_id")
    for oid, g in team.groupby("owner_id"):
        if len(g) > 1:
            log.append({"table": "team", "check": "owner_name_conflict", "severity": "warning",
                        "record_id": oid, "detail": "; ".join(g.owner_name)})
    team = team.drop_duplicates(subset=["owner_id"])

    tables = {}
    for sheet, (_, table, key) in SOURCES.items():
        df = raw[sheet].copy()
        df = dedupe(df, key, table, log)
        for c in df.columns:
            if c in DATETIME_COLS:
                df[c] = to_iso(df[c])
        for c in ("proposed_value_inr", "confirmed_value_inr", "qualified_brands_goal", "confirmed_partnerships_goal"):
            if c in df.columns:
                df[c] = pd.to_numeric(df[c], errors="coerce").astype("Int64")
        if "fictional" in df.columns:
            df["fictional"] = df["fictional"].astype(str).str.lower().isin(["true", "1"]).astype(int)
        df = df[KEEP[table]]
        df = df.astype(object).where(df.notna(), None)
        tables[table] = df

    if db_path.exists():
        db_path.unlink()
    con = sqlite3.connect(db_path)
    con.executescript((Path(__file__).parent / "schema.sql").read_text())
    con.executemany("INSERT INTO team(owner_id, owner_name) VALUES (?,?)", team.itertuples(index=False))
    for table in ["event", "targets", "sponsor_campaigns", "brands", "contacts", "interactions",
                  "qualification_history", "opportunities", "opportunity_history", "activations"]:
        df = tables[table]
        cols = ",".join(df.columns)
        ph = ",".join("?" * len(df.columns))
        con.executemany(f"INSERT INTO {table}({cols}) VALUES ({ph})", df.itertuples(index=False, name=None))
    con.executemany(
        "INSERT INTO data_quality_log(stage, table_name, check_name, severity, record_id, detail) VALUES ('ingest',?,?,?,?,?)",
        [(r["table"], r["check"], r["severity"], r["record_id"], r["detail"]) for r in log])
    con.commit()
    con.close()
    return {"db": str(db_path), "log": log}


if __name__ == "__main__":
    src = sys.argv[1] if len(sys.argv) > 1 else "data/raw/Sponsor_Dataset.xlsx"
    out = sys.argv[2] if len(sys.argv) > 2 else "build/campusfest.db"
    res = build(src, out)
    for r in res["log"]:
        if r["severity"] != "info" or r["check"] == "import_retry_dedup":
            print(f"[{r['severity']}] {r['table']}: {r['check']} {r['record_id'] or ''} {r['detail']}")
    print("Built", res["db"])
