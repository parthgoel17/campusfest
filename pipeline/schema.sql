-- CampusFest sponsorship: historical source tables (Reference A).
-- Timestamps are ISO-8601 text with +05:30 (IST); lexical order == time order.
-- Foreign keys are declared for documentation/portability; integrity is checked by validate.py
-- (SQLite does not enforce them unless PRAGMA foreign_keys=ON), so dirty test data still loads.

CREATE TABLE event (
  event_name TEXT, history_start TEXT, history_end TEXT,
  event_starts_at TEXT, event_ends_at TEXT, timezone TEXT, currency TEXT, fictional INTEGER
);

CREATE TABLE team (
  owner_id TEXT PRIMARY KEY, owner_name TEXT NOT NULL
);

CREATE TABLE targets (
  effective_at TEXT PRIMARY KEY, target_version TEXT,
  qualified_brands_goal INTEGER, confirmed_partnerships_goal INTEGER
);

CREATE TABLE sponsor_campaigns (
  sponsor_campaign_id TEXT PRIMARY KEY, campaign_name TEXT, channel TEXT, objective TEXT, audience TEXT,
  owner_id TEXT REFERENCES team(owner_id), planned_start_at TEXT, planned_end_at TEXT, created_at TEXT
);

CREATE TABLE brands (
  brand_id TEXT PRIMARY KEY, brand_name TEXT, industry TEXT,
  owner_id TEXT REFERENCES team(owner_id), created_at TEXT
);

CREATE TABLE contacts (
  contact_id TEXT PRIMARY KEY, contact_name TEXT, job_title TEXT,
  brand_id TEXT REFERENCES brands(brand_id), created_at TEXT
);

CREATE TABLE interactions (
  interaction_id TEXT PRIMARY KEY, attempt_id TEXT, origin_interaction_id TEXT,
  brand_id TEXT REFERENCES brands(brand_id), contact_id TEXT REFERENCES contacts(contact_id),
  sponsor_campaign_id TEXT REFERENCES sponsor_campaigns(sponsor_campaign_id),
  owner_id TEXT REFERENCES team(owner_id), channel TEXT, event_type TEXT, outcome TEXT, summary TEXT,
  occurred_at TEXT
);

CREATE TABLE qualification_history (
  history_id TEXT PRIMARY KEY, brand_id TEXT REFERENCES brands(brand_id),
  qualification_status TEXT, reason TEXT,
  sponsor_campaign_id TEXT REFERENCES sponsor_campaigns(sponsor_campaign_id), effective_at TEXT
);

CREATE TABLE opportunities (
  opportunity_id TEXT PRIMARY KEY, opportunity_name TEXT, brand_id TEXT REFERENCES brands(brand_id),
  primary_contact_id TEXT REFERENCES contacts(contact_id),
  sponsor_campaign_id TEXT REFERENCES sponsor_campaigns(sponsor_campaign_id),
  support_type TEXT, created_at TEXT
);

CREATE TABLE opportunity_history (
  history_id TEXT PRIMARY KEY, opportunity_id TEXT REFERENCES opportunities(opportunity_id),
  brand_id TEXT REFERENCES brands(brand_id), owner_id TEXT REFERENCES team(owner_id),
  stage TEXT, proposed_value_inr INTEGER, confirmed_value_inr INTEGER, effective_at TEXT
);

CREATE TABLE activations (
  activation_id TEXT PRIMARY KEY, brand_id TEXT REFERENCES brands(brand_id),
  opportunity_id TEXT REFERENCES opportunities(opportunity_id),
  attendee_campaign_id TEXT, attendee_campaign_name TEXT, activation_note TEXT, linked_at TEXT
);

CREATE TABLE data_quality_log (
  id INTEGER PRIMARY KEY AUTOINCREMENT, stage TEXT, table_name TEXT, check_name TEXT,
  severity TEXT, record_id TEXT, detail TEXT
);

CREATE INDEX ix_int_brand ON interactions(brand_id, occurred_at);
CREATE INDEX ix_int_origin ON interactions(origin_interaction_id);
CREATE INDEX ix_qh_brand ON qualification_history(brand_id, effective_at);
CREATE INDEX ix_oh_opp ON opportunity_history(opportunity_id, effective_at);
