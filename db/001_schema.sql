-- CampusFest Sponsorship Growth Center — Postgres schema (Supabase-compatible)
-- Historical tables mirror the source pack (Reference A). Every fact table carries `source`:
--   'historical' = supplied dataset, 'app' = entered in the product, 'simulated' = demo/forecast data.
-- Histories are append-only full-state versions; an edit is a new version, never an UPDATE.

-- Safe to re-run: drops only this app's objects (never the schema itself, which Supabase manages).
DROP TABLE IF EXISTS plan_settings, activity_log, payments, invoices, budget_lines, team_allocations, strategies, tasks, campaign_plan, app_config, stage_config,
  data_quality_log, activations, opportunity_history, opportunities, qualification_history, interactions, contacts,
  brands, sponsor_campaigns, targets, team, packages, event CASCADE;
DROP SEQUENCE IF EXISTS app_id_seq;

-- Report times in IST. Set at database level because connection poolers ignore per-connection settings.
DO $$ BEGIN EXECUTE format('ALTER DATABASE %I SET timezone TO %L', current_database(), 'Asia/Kolkata'); END $$;

-- ---------------------------------------------------------------- reference data
CREATE TABLE event (
  event_name text, history_start date, history_end date,
  event_starts_at timestamptz, event_ends_at timestamptz,
  timezone text, currency text, fictional boolean
);

CREATE TABLE team (
  owner_id text PRIMARY KEY, owner_name text NOT NULL, role text,
  hours_per_week numeric NOT NULL DEFAULT 0 CHECK (hours_per_week >= 0),
  source text NOT NULL DEFAULT 'historical'
);

CREATE TABLE targets (
  effective_at timestamptz PRIMARY KEY, target_version text,
  qualified_brands_goal int, confirmed_partnerships_goal int,
  source text NOT NULL DEFAULT 'historical'
);

CREATE TABLE sponsor_campaigns (
  sponsor_campaign_id text PRIMARY KEY, campaign_name text NOT NULL, channel text NOT NULL,
  objective text, audience text, owner_id text REFERENCES team(owner_id),
  planned_start_at timestamptz, planned_end_at timestamptz, created_at timestamptz,
  source text NOT NULL DEFAULT 'historical'
);

CREATE TABLE brands (
  brand_id text PRIMARY KEY, brand_name text NOT NULL, industry text,
  owner_id text REFERENCES team(owner_id), created_at timestamptz,
  source text NOT NULL DEFAULT 'historical'
);

CREATE TABLE contacts (
  contact_id text PRIMARY KEY, contact_name text, job_title text,
  brand_id text NOT NULL REFERENCES brands(brand_id), created_at timestamptz,
  source text NOT NULL DEFAULT 'historical'
);

CREATE TABLE interactions (
  interaction_id text PRIMARY KEY, attempt_id text, origin_interaction_id text,
  brand_id text NOT NULL REFERENCES brands(brand_id), contact_id text REFERENCES contacts(contact_id),
  sponsor_campaign_id text REFERENCES sponsor_campaigns(sponsor_campaign_id),
  owner_id text REFERENCES team(owner_id), channel text, event_type text NOT NULL, outcome text,
  summary text, occurred_at timestamptz NOT NULL,
  source text NOT NULL DEFAULT 'historical'
);

CREATE TABLE qualification_history (
  history_id text PRIMARY KEY, brand_id text NOT NULL REFERENCES brands(brand_id),
  qualification_status text NOT NULL
    CHECK (qualification_status IN ('unreviewed','engaged','qualified','unqualified','dormant')),
  reason text, sponsor_campaign_id text REFERENCES sponsor_campaigns(sponsor_campaign_id),
  effective_at timestamptz NOT NULL,
  source text NOT NULL DEFAULT 'historical'
);

-- Sponsorship packages for the planned festival (one source for the app, the forecast and the copilot).
CREATE TABLE packages (
  tier_id text PRIMARY KEY, label text NOT NULL, capacity int NOT NULL CHECK (capacity >= 0),
  price_inr bigint NOT NULL CHECK (price_inr > 0), premium_price_inr bigint CHECK (premium_price_inr IS NULL OR premium_price_inr > 0),
  sort_order int NOT NULL
);

CREATE TABLE opportunities (
  opportunity_id text PRIMARY KEY, opportunity_name text, brand_id text NOT NULL REFERENCES brands(brand_id),
  primary_contact_id text REFERENCES contacts(contact_id),
  sponsor_campaign_id text REFERENCES sponsor_campaigns(sponsor_campaign_id),
  support_type text NOT NULL CHECK (support_type IN ('cash','in_kind')),
  created_at timestamptz NOT NULL,
  source text NOT NULL DEFAULT 'historical',
  -- Package the deal is being sold against. Optional; when blank the app infers it from the deal's value.
  -- A current attribute, not versioned: it describes the plan for the deal, not its history.
  proposed_tier text REFERENCES packages(tier_id)
);

CREATE TABLE opportunity_history (
  history_id text PRIMARY KEY, opportunity_id text NOT NULL REFERENCES opportunities(opportunity_id),
  brand_id text REFERENCES brands(brand_id), owner_id text REFERENCES team(owner_id),
  stage text NOT NULL CHECK (stage IN ('prospecting','contacted','proposal_sent','negotiating','partner_confirmed','lost','withdrawn')),
  proposed_value_inr bigint, confirmed_value_inr bigint NOT NULL DEFAULT 0,
  effective_at timestamptz NOT NULL, note text,
  source text NOT NULL DEFAULT 'historical',
  CHECK ((stage = 'partner_confirmed' AND confirmed_value_inr > 0) OR (stage <> 'partner_confirmed' AND confirmed_value_inr = 0))
);

CREATE TABLE activations (
  activation_id text PRIMARY KEY, brand_id text REFERENCES brands(brand_id),
  opportunity_id text REFERENCES opportunities(opportunity_id),
  attendee_campaign_id text, attendee_campaign_name text, activation_note text, linked_at timestamptz,
  source text NOT NULL DEFAULT 'historical'
);

CREATE TABLE data_quality_log (
  id bigserial PRIMARY KEY, stage text, table_name text, check_name text,
  severity text, record_id text, detail text
);

-- ---------------------------------------------------------------- configuration
-- Alert thresholds: longest time any WON deal spent in each stage (recalibrate via stage_durations()).
CREATE TABLE stage_config (
  stage text PRIMARY KEY, sort_order int, max_days_won numeric, remaining_days_to_close numeric
);
CREATE TABLE app_config (
  key text PRIMARY KEY, value numeric, note text
);

-- ---------------------------------------------------------------- management (live operations)
CREATE TABLE campaign_plan (
  sponsor_campaign_id text PRIMARY KEY REFERENCES sponsor_campaigns(sponsor_campaign_id),
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active','paused','stopped','experiment')),
  decision text CHECK (decision IN ('scale','change','stop','hold')),
  decision_rationale text, budget_inr bigint NOT NULL DEFAULT 0,
  updated_at timestamptz NOT NULL DEFAULT now(), updated_by text
);

CREATE TABLE tasks (
  task_id bigserial PRIMARY KEY,
  title text NOT NULL, description text,
  owner_id text REFERENCES team(owner_id),
  due_date date, priority text NOT NULL DEFAULT 'medium' CHECK (priority IN ('high','medium','low')),
  status text NOT NULL DEFAULT 'todo' CHECK (status IN ('todo','in_progress','done','cancelled')),
  related_type text CHECK (related_type IN ('brand','opportunity','campaign','strategy','invoice')),
  related_id text,
  origin text NOT NULL DEFAULT 'manual' CHECK (origin IN ('manual','copilot','alert','example')),
  evidence text,
  created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now(),
  completed_at timestamptz
);

-- Growth strategies (the five bets plus the capped cold pilot). Used by budget and team-hours.
CREATE TABLE strategies (
  strategy_id text PRIMARY KEY, name text NOT NULL, description text, sort_order int
);

-- Acquisition budget. planned = allocation, committed = agreed but unpaid, spent = paid.
-- Plan rows are assumptions (source='plan'); rows added in the app are source='app'.
CREATE TABLE budget_lines (
  line_id bigserial PRIMARY KEY, category text NOT NULL,
  strategy_id text REFERENCES strategies(strategy_id),
  planned_inr bigint NOT NULL DEFAULT 0 CHECK (planned_inr >= 0),
  committed_inr bigint NOT NULL DEFAULT 0 CHECK (committed_inr >= 0),
  spent_inr bigint NOT NULL DEFAULT 0 CHECK (spent_inr >= 0),
  note text, source text NOT NULL DEFAULT 'plan'
);

-- Weekly team-hours each person gives to each strategy (assumption-labelled plan, editable).
CREATE TABLE team_allocations (
  owner_id text NOT NULL REFERENCES team(owner_id) ON DELETE CASCADE,
  strategy_id text NOT NULL REFERENCES strategies(strategy_id),
  hours_per_week numeric NOT NULL CHECK (hours_per_week >= 0),
  PRIMARY KEY (owner_id, strategy_id)
);

-- Cash layer. The source dataset has NO receipts: these tables start empty for history and are
-- filled in the app ('app') or by clearly-labelled demo/forecast data ('simulated').
CREATE TABLE invoices (
  invoice_id bigserial PRIMARY KEY,
  opportunity_id text NOT NULL REFERENCES opportunities(opportunity_id),
  amount_inr bigint NOT NULL CHECK (amount_inr > 0),
  issued_at timestamptz NOT NULL, due_at timestamptz NOT NULL,
  terms text, status text NOT NULL DEFAULT 'open' CHECK (status IN ('open','paid','void')),
  source text NOT NULL DEFAULT 'app' CHECK (source IN ('app','simulated')),
  -- Pay date the sponsor committed to (S2: structured collection). Optional.
  promised_pay_date date
);
CREATE TABLE payments (
  payment_id bigserial PRIMARY KEY,
  invoice_id bigint NOT NULL REFERENCES invoices(invoice_id),
  amount_inr bigint NOT NULL CHECK (amount_inr > 0),
  received_at timestamptz NOT NULL,
  source text NOT NULL DEFAULT 'app' CHECK (source IN ('app','simulated'))
);

-- Forecast settings saved from the Plan page; the copilot uses the same settings. One row.
CREATE TABLE plan_settings (
  id int PRIMARY KEY DEFAULT 1 CHECK (id = 1),
  params jsonb NOT NULL CHECK (jsonb_typeof(params) = 'object'),
  updated_at timestamptz NOT NULL DEFAULT now(), updated_by text
);

CREATE TABLE activity_log (
  id bigserial PRIMARY KEY, at timestamptz NOT NULL DEFAULT now(), actor text,
  action text NOT NULL, entity_type text, entity_id text, detail jsonb
);

CREATE INDEX ix_int_brand ON interactions(brand_id, occurred_at);
CREATE INDEX ix_int_origin ON interactions(origin_interaction_id);
CREATE INDEX ix_int_campaign ON interactions(sponsor_campaign_id, occurred_at);
CREATE INDEX ix_qh_brand ON qualification_history(brand_id, effective_at DESC);
CREATE INDEX ix_oh_opp ON opportunity_history(opportunity_id, effective_at DESC);
CREATE INDEX ix_tasks_status ON tasks(status, due_date);
