-- CampusFest Sponsorship Growth Center: complete database setup (schema, metrics, app functions, seed).
-- Paste into Supabase > SQL Editor and Run. Safe to re-run: it resets this app's tables to the source data.

-- ===================== db/001_schema.sql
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

-- ===================== db/002_metrics.sql
-- Read-side metric functions. Every function takes an as-of DATE: the snapshot is the END of that
-- day in IST (exclusive cutoff = next midnight IST). Latest version <= cutoff per entity; no leakage.
-- These are the single source of truth for the dashboard AND the copilot.

CREATE OR REPLACE FUNCTION cf_cutoff(p date) RETURNS timestamptz LANGUAGE sql IMMUTABLE AS
$$ SELECT ((p + 1)::timestamp AT TIME ZONE 'Asia/Kolkata') $$;

-- 23:59:59 IST on p: the "now" used for ageing (matches the Python reference).
CREATE OR REPLACE FUNCTION cf_eod(p date) RETURNS timestamptz LANGUAGE sql IMMUTABLE AS
$$ SELECT cf_cutoff(p) - interval '1 second' $$;

CREATE OR REPLACE FUNCTION days_between(a timestamptz, b timestamptz) RETURNS numeric LANGUAGE sql IMMUTABLE AS
$$ SELECT round((extract(epoch FROM (b - a)) / 86400)::numeric, 2) $$;

CREATE OR REPLACE FUNCTION cfg(k text) RETURNS numeric LANGUAGE sql STABLE AS
$$ SELECT value FROM app_config WHERE key = k $$;

CREATE OR REPLACE FUNCTION channel_group(ch text) RETURNS text LANGUAGE sql IMMUTABLE AS
$$ SELECT CASE WHEN ch IN ('introduction','web_inbound') THEN 'warm' ELSE 'cold' END $$;

CREATE OR REPLACE FUNCTION default_as_of() RETURNS date LANGUAGE sql STABLE AS
$$ SELECT history_end FROM event LIMIT 1 $$;

-- ---------------------------------------------------------------- as-of views
CREATE OR REPLACE FUNCTION qual_asof(p date) RETURNS SETOF qualification_history LANGUAGE sql STABLE AS $$
  SELECT DISTINCT ON (brand_id) * FROM qualification_history
  WHERE effective_at < cf_cutoff(p)
  ORDER BY brand_id, effective_at DESC, history_id DESC
$$;

-- Same as qual_asof / opps_asof, optionally restricted to the supplied dataset (ignores app edits).
CREATE OR REPLACE FUNCTION qual_asof_src(p date, p_historical_only boolean) RETURNS SETOF qualification_history LANGUAGE sql STABLE AS $$
  SELECT DISTINCT ON (brand_id) * FROM qualification_history
  WHERE effective_at < cf_cutoff(p) AND (NOT p_historical_only OR source = 'historical')
  ORDER BY brand_id, effective_at DESC, history_id DESC
$$;

CREATE OR REPLACE FUNCTION opps_asof(p date) RETURNS TABLE (
  opportunity_id text, opportunity_name text, brand_id text, sponsor_campaign_id text, support_type text,
  primary_contact_id text, created_at timestamptz, stage text, proposed_value_inr bigint,
  confirmed_value_inr bigint, owner_id text, stage_since timestamptz, version_source text
) LANGUAGE sql STABLE AS $$
  SELECT o.opportunity_id, o.opportunity_name, o.brand_id, o.sponsor_campaign_id, o.support_type,
         o.primary_contact_id, o.created_at, l.stage, l.proposed_value_inr, l.confirmed_value_inr,
         l.owner_id, l.effective_at, l.source
  FROM opportunities o
  JOIN (SELECT DISTINCT ON (h.opportunity_id) h.* FROM opportunity_history h
        WHERE h.effective_at < cf_cutoff(p)
        ORDER BY h.opportunity_id, h.effective_at DESC, h.history_id DESC) l USING (opportunity_id)
  WHERE o.created_at < cf_cutoff(p)
$$;

CREATE OR REPLACE FUNCTION opps_asof_src(p date, p_historical_only boolean) RETURNS TABLE (
  opportunity_id text, opportunity_name text, brand_id text, sponsor_campaign_id text, support_type text,
  primary_contact_id text, created_at timestamptz, stage text, proposed_value_inr bigint,
  confirmed_value_inr bigint, owner_id text, stage_since timestamptz, version_source text
) LANGUAGE sql STABLE AS $$
  SELECT o.opportunity_id, o.opportunity_name, o.brand_id, o.sponsor_campaign_id, o.support_type,
         o.primary_contact_id, o.created_at, l.stage, l.proposed_value_inr, l.confirmed_value_inr,
         l.owner_id, l.effective_at, l.source
  FROM opportunities o
  JOIN (SELECT DISTINCT ON (h.opportunity_id) h.* FROM opportunity_history h
        WHERE h.effective_at < cf_cutoff(p) AND (NOT p_historical_only OR h.source = 'historical')
        ORDER BY h.opportunity_id, h.effective_at DESC, h.history_id DESC) l USING (opportunity_id)
  WHERE o.created_at < cf_cutoff(p) AND (NOT p_historical_only OR o.source = 'historical')
$$;

CREATE OR REPLACE FUNCTION target_asof(p date) RETURNS SETOF targets LANGUAGE sql STABLE AS $$
  SELECT * FROM targets WHERE effective_at < cf_cutoff(p) ORDER BY effective_at DESC LIMIT 1
$$;

-- ---------------------------------------------------------------- headline KPIs
CREATE OR REPLACE FUNCTION kpis(p date) RETURNS jsonb LANGUAGE sql STABLE AS $$
WITH ints AS (SELECT * FROM interactions WHERE occurred_at < cf_cutoff(p)),
o AS (SELECT * FROM opps_asof(p)),
q AS (SELECT * FROM qual_asof(p)),
t AS (SELECT * FROM target_asof(p)),
-- Cash: only receipts visible at the snapshot. PRIMARY KPI = received before the festival opened.
pay AS (SELECT count(*) AS n,
  coalesce(sum(amount_inr) FILTER (WHERE received_at < (SELECT event_starts_at FROM event LIMIT 1)),0) AS pre,
  coalesce(sum(amount_inr) FILTER (WHERE received_at < (SELECT event_starts_at FROM event LIMIT 1) AND source='app'),0) AS pre_app,
  coalesce(sum(amount_inr) FILTER (WHERE received_at < (SELECT event_starts_at FROM event LIMIT 1) AND source='simulated'),0) AS pre_sim,
  coalesce(sum(amount_inr) FILTER (WHERE received_at >= (SELECT event_starts_at FROM event LIMIT 1)),0) AS post,
  coalesce(sum(amount_inr),0) AS total
  FROM payments WHERE received_at < cf_cutoff(p)),
b AS (SELECT
  (SELECT count(*) FROM brands WHERE created_at < cf_cutoff(p)) AS brands_in_research,
  (SELECT count(*) FROM ints WHERE event_type IN ('outreach_sent','introduction_received','web_inbound')) AS outreach_attempts,
  (SELECT count(DISTINCT brand_id) FROM ints WHERE event_type IN ('outreach_sent','introduction_received','web_inbound')) AS brands_contacted,
  (SELECT count(DISTINCT brand_id) FROM ints WHERE event_type='replied') AS brands_replied,
  (SELECT count(DISTINCT brand_id) FROM ints WHERE event_type='replied' AND outcome='positive') AS brands_positive_reply,
  (SELECT count(DISTINCT brand_id) FROM ints WHERE event_type='web_inbound') AS brands_inbound,
  (SELECT count(DISTINCT brand_id) FROM ints WHERE event_type='meeting_held') AS brands_meeting_held,
  (SELECT count(*) FROM q WHERE qualification_status='qualified') AS qualified_brands,
  (SELECT count(*) FROM o) AS opportunities_created,
  (SELECT count(DISTINCT opportunity_id) FROM opportunity_history
     WHERE effective_at < cf_cutoff(p) AND stage IN ('proposal_sent','negotiating','partner_confirmed')
       AND opportunity_id IN (SELECT opportunity_id FROM o)) AS opportunities_reached_proposal,
  (SELECT count(*) FROM o WHERE stage IN ('prospecting','contacted','proposal_sent','negotiating')) AS open_opportunities,
  (SELECT coalesce(sum(proposed_value_inr),0) FROM o WHERE stage IN ('prospecting','contacted','proposal_sent','negotiating')) AS open_pipeline_value_inr,
  (SELECT count(*) FROM o WHERE stage='partner_confirmed') AS confirmed_partnerships,
  (SELECT count(*) FROM o WHERE stage='partner_confirmed' AND support_type='cash') AS confirmed_cash_partnerships,
  (SELECT coalesce(sum(confirmed_value_inr),0) FROM o WHERE stage='partner_confirmed') AS confirmed_value_inr,
  (SELECT coalesce(sum(confirmed_value_inr),0) FROM o WHERE stage='partner_confirmed' AND support_type='cash') AS confirmed_cash_value_inr,
  (SELECT coalesce(sum(confirmed_value_inr),0) FROM o WHERE stage='partner_confirmed' AND support_type='in_kind') AS confirmed_in_kind_value_inr,
  (SELECT count(*) FROM o WHERE stage='lost') AS lost_opportunities,
  (SELECT count(*) FROM o WHERE stage='withdrawn') AS withdrawn_opportunities
)
SELECT jsonb_build_object(
  'as_of', to_char(p, 'YYYY-MM-DD'),
  'brands_in_research', b.brands_in_research, 'outreach_attempts', b.outreach_attempts,
  'brands_contacted', b.brands_contacted, 'brands_replied', b.brands_replied,
  'brands_positive_reply', b.brands_positive_reply, 'brands_inbound', b.brands_inbound,
  'brands_meeting_held', b.brands_meeting_held, 'qualified_brands', b.qualified_brands,
  'opportunities_created', b.opportunities_created, 'opportunities_reached_proposal', b.opportunities_reached_proposal,
  'open_opportunities', b.open_opportunities, 'open_pipeline_value_inr', b.open_pipeline_value_inr,
  'confirmed_partnerships', b.confirmed_partnerships, 'confirmed_cash_partnerships', b.confirmed_cash_partnerships,
  'confirmed_value_inr', b.confirmed_value_inr, 'confirmed_cash_value_inr', b.confirmed_cash_value_inr,
  'confirmed_in_kind_value_inr', b.confirmed_in_kind_value_inr,
  'lost_opportunities', b.lost_opportunities, 'withdrawn_opportunities', b.withdrawn_opportunities,
  'target_version', t.target_version,
  'qualified_brands_goal', t.qualified_brands_goal,
  'confirmed_partnerships_goal', t.confirmed_partnerships_goal,
  'qualified_brands_vs_goal', b.qualified_brands - t.qualified_brands_goal,
  'confirmed_partnerships_vs_goal', b.confirmed_partnerships - t.confirmed_partnerships_goal,
  'win_rate_closed', CASE WHEN (b.confirmed_partnerships + b.lost_opportunities + b.withdrawn_opportunities) > 0
       THEN round(b.confirmed_partnerships::numeric / (b.confirmed_partnerships + b.lost_opportunities + b.withdrawn_opportunities), 4) END,
  'days_to_festival', (SELECT days_between(cf_eod(p), event_starts_at) FROM event LIMIT 1),
  'cash_collected_inr', CASE WHEN pay.n > 0 THEN pay.pre END,
  'cash_collected_before_festival_recorded_inr', pay.pre_app,
  'cash_collected_before_festival_simulated_inr', pay.pre_sim,
  'cash_collected_after_festival_inr', pay.post,
  'cash_collected_total_inr', CASE WHEN pay.n > 0 THEN pay.total END,
  'cash_collected_note', CASE WHEN pay.n = 0
      THEN 'The source data has no payment or bank-receipt records; confirmed value is not cash received.'
      ELSE 'cash_collected_inr counts only receipts before the festival opened (the objective). Receipts come from the app (recorded) or demo data (simulated); the historical source has none.' END
) FROM b LEFT JOIN t ON true CROSS JOIN pay
$$;

-- ---------------------------------------------------------------- funnel
CREATE OR REPLACE FUNCTION funnel(p date) RETURNS jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE k jsonb := kpis(p); engaged int; stages jsonb := '[]'::jsonb; prev numeric := NULL; r record;
BEGIN
  SELECT count(DISTINCT brand_id) INTO engaged FROM interactions
  WHERE occurred_at < cf_cutoff(p) AND event_type IN ('replied','web_inbound');
  FOR r IN SELECT * FROM (VALUES
      (1, 'Brands in research', (k->>'brands_in_research')::numeric, 'brands'),
      (2, 'Brands contacted', (k->>'brands_contacted')::numeric, 'brands'),
      (3, 'Brands replied / inbound', engaged::numeric, 'brands'),
      (4, 'Brands with meeting held', (k->>'brands_meeting_held')::numeric, 'brands'),
      (5, 'Qualified brands', (k->>'qualified_brands')::numeric, 'brands'),
      (6, 'Opportunities created', (k->>'opportunities_created')::numeric, 'opportunities'),
      (7, 'Reached proposal', (k->>'opportunities_reached_proposal')::numeric, 'opportunities'),
      (8, 'Confirmed partnerships', (k->>'confirmed_partnerships')::numeric, 'opportunities'),
      (9, 'Confirmed cash partnerships', (k->>'confirmed_cash_partnerships')::numeric, 'opportunities'),
      (10, 'Cash collected', NULL::numeric, 'not in source')) v(ord, stage, n, unit) ORDER BY ord
  LOOP
    stages := stages || jsonb_build_object('stage', r.stage, 'count', r.n, 'unit', r.unit,
      'conversion_from_previous', CASE WHEN r.n IS NOT NULL AND prev > 0 THEN round(r.n / prev, 4) END);
    IF r.n IS NOT NULL THEN prev := r.n; END IF;
  END LOOP;
  RETURN stages;
END $$;

-- ---------------------------------------------------------------- campaigns
CREATE OR REPLACE FUNCTION campaign_performance(p date) RETURNS jsonb LANGUAGE sql STABLE AS $$
WITH ints AS (SELECT * FROM interactions WHERE occurred_at < cf_cutoff(p)),
roots AS (SELECT i.*, row_number() OVER (PARTITION BY sponsor_campaign_id, contact_id ORDER BY occurred_at, interaction_id) AS attempt_no
          FROM ints i WHERE event_type IN ('outreach_sent','introduction_received','web_inbound')),
o AS (SELECT * FROM opps_asof(p)),
q AS (SELECT * FROM qual_asof(p)),
rows AS (
  SELECT c.sponsor_campaign_id, c.campaign_name, c.channel, channel_group(c.channel) AS channel_group,
    tm.owner_name AS campaign_owner, cp.status AS plan_status, cp.decision AS plan_decision,
    cp.decision_rationale AS plan_rationale, cp.budget_inr AS plan_budget_inr,
    (SELECT count(*) FROM roots r WHERE r.sponsor_campaign_id=c.sponsor_campaign_id) AS outreach_attempts,
    (SELECT count(*) FROM roots r WHERE r.sponsor_campaign_id=c.sponsor_campaign_id AND attempt_no>1) AS follow_up_attempts,
    (SELECT count(DISTINCT brand_id) FROM ints i WHERE i.sponsor_campaign_id=c.sponsor_campaign_id) AS brands_touched,
    (SELECT count(*) FROM ints i WHERE i.sponsor_campaign_id=c.sponsor_campaign_id AND event_type='replied') AS replies,
    (SELECT count(*) FROM ints i WHERE i.sponsor_campaign_id=c.sponsor_campaign_id AND event_type='replied' AND outcome='positive') AS positive_replies,
    (SELECT count(*) FROM ints i WHERE i.sponsor_campaign_id=c.sponsor_campaign_id AND event_type='opt_out') AS opt_outs,
    (SELECT count(DISTINCT brand_id) FROM ints i WHERE i.sponsor_campaign_id=c.sponsor_campaign_id AND event_type='meeting_held') AS brands_meeting_held,
    (SELECT count(*) FROM q WHERE q.sponsor_campaign_id=c.sponsor_campaign_id AND q.qualification_status='qualified') AS qualified_brands,
    (SELECT count(*) FROM o WHERE o.sponsor_campaign_id=c.sponsor_campaign_id) AS opportunities,
    (SELECT count(*) FROM o WHERE o.sponsor_campaign_id=c.sponsor_campaign_id AND stage IN ('prospecting','contacted','proposal_sent','negotiating')) AS open_opportunities,
    (SELECT count(*) FROM o WHERE o.sponsor_campaign_id=c.sponsor_campaign_id AND stage='partner_confirmed') AS confirmed,
    (SELECT count(*) FROM o WHERE o.sponsor_campaign_id=c.sponsor_campaign_id AND stage='partner_confirmed' AND support_type='cash') AS confirmed_cash,
    (SELECT coalesce(sum(confirmed_value_inr),0) FROM o WHERE o.sponsor_campaign_id=c.sponsor_campaign_id AND stage='partner_confirmed' AND support_type='cash') AS confirmed_cash_value_inr,
    (SELECT coalesce(sum(confirmed_value_inr),0) FROM o WHERE o.sponsor_campaign_id=c.sponsor_campaign_id AND stage='partner_confirmed') AS confirmed_value_inr,
    (SELECT count(*) FROM o WHERE o.sponsor_campaign_id=c.sponsor_campaign_id AND stage IN ('lost','withdrawn')) AS lost_or_withdrawn,
    (SELECT coalesce(sum(proposed_value_inr),0) FROM o WHERE o.sponsor_campaign_id=c.sponsor_campaign_id AND stage IN ('prospecting','contacted','proposal_sent','negotiating')) AS open_pipeline_value_inr
  FROM sponsor_campaigns c
  LEFT JOIN team tm ON tm.owner_id=c.owner_id
  LEFT JOIN campaign_plan cp ON cp.sponsor_campaign_id=c.sponsor_campaign_id
  WHERE c.created_at < cf_cutoff(p))
SELECT coalesce(jsonb_agg(to_jsonb(r) || jsonb_build_object(
    'reply_rate', CASE WHEN r.outreach_attempts>0 THEN round(r.replies::numeric/r.outreach_attempts,4) END,
    'win_rate_closed', CASE WHEN r.confirmed + r.lost_or_withdrawn > 0 THEN round(r.confirmed::numeric/(r.confirmed + r.lost_or_withdrawn),4) END,
    'opportunity_to_confirmed', CASE WHEN r.opportunities>0 THEN round(r.confirmed::numeric/r.opportunities,4) END)
  ORDER BY r.sponsor_campaign_id), '[]'::jsonb) FROM rows r
$$;

CREATE OR REPLACE FUNCTION follow_up_effect(p date) RETURNS jsonb LANGUAGE sql STABLE AS $$
WITH ints AS (SELECT * FROM interactions WHERE occurred_at < cf_cutoff(p)),
roots AS (SELECT i.*, row_number() OVER (PARTITION BY sponsor_campaign_id, contact_id ORDER BY occurred_at, interaction_id) AS attempt_no
          FROM ints i WHERE event_type IN ('outreach_sent','introduction_received','web_inbound')),
flags AS (SELECT r.sponsor_campaign_id, r.attempt_no,
   EXISTS(SELECT 1 FROM ints c WHERE c.origin_interaction_id=r.interaction_id AND c.event_type='replied')::int AS rep,
   EXISTS(SELECT 1 FROM ints c WHERE c.origin_interaction_id=r.interaction_id AND c.event_type='replied' AND c.outcome='positive')::int AS pos,
   EXISTS(SELECT 1 FROM ints c WHERE c.origin_interaction_id=r.interaction_id AND c.event_type='meeting_held')::int AS mtg
  FROM roots r),
agg AS (SELECT sponsor_campaign_id, attempt_no, count(*) AS attempts,
   round(avg(rep),4) AS reply_rate, round(avg(pos),4) AS positive_rate, round(avg(mtg),4) AS meeting_rate
  FROM flags GROUP BY 1,2)
SELECT coalesce(jsonb_agg(to_jsonb(agg) ORDER BY sponsor_campaign_id, attempt_no), '[]'::jsonb) FROM agg
$$;

-- ---------------------------------------------------------------- pipeline health
CREATE OR REPLACE FUNCTION pipeline(p date) RETURNS jsonb LANGUAGE sql STABLE AS $$
WITH ev AS (SELECT event_starts_at FROM event LIMIT 1),
base AS (
  SELECT o.*, b.brand_name, b.industry, tm.owner_name, c.campaign_name, c.channel,
         channel_group(c.channel) AS channel_group, q.qualification_status AS brand_qualification,
         days_between(o.stage_since, cf_eod(p)) AS days_in_stage,
         days_between(cf_eod(p), ev.event_starts_at) AS days_to_festival,
         sc.max_days_won, sc.remaining_days_to_close,
         (SELECT count(*) FROM tasks t WHERE t.related_type='opportunity' AND t.related_id=o.opportunity_id
            AND t.status IN ('todo','in_progress')) AS open_tasks,
         (SELECT min(due_date) FROM tasks t WHERE t.related_type='opportunity' AND t.related_id=o.opportunity_id
            AND t.status IN ('todo','in_progress')) AS next_task_due
  FROM opps_asof(p) o
  JOIN brands b USING (brand_id)
  CROSS JOIN ev
  LEFT JOIN team tm ON tm.owner_id=o.owner_id
  LEFT JOIN sponsor_campaigns c ON c.sponsor_campaign_id=o.sponsor_campaign_id
  LEFT JOIN qual_asof(p) q ON q.brand_id=o.brand_id
  LEFT JOIN stage_config sc ON sc.stage=o.stage),
r AS (
  SELECT base.*,
    CASE WHEN stage IN ('prospecting','contacted','proposal_sent','negotiating') THEN array_remove(ARRAY[
      CASE WHEN brand_qualification IN ('dormant','unqualified') THEN 'brand is ' || brand_qualification END,
      CASE WHEN days_in_stage >= cfg('stall_days') THEN format('no stage movement for %s days', floor(days_in_stage)) END,
      CASE WHEN days_to_festival < remaining_days_to_close THEN format('typical time to close from %s (%sd) exceeds days left (%sd)',
           stage, remaining_days_to_close::int, greatest(round(days_to_festival), 0)::int) END
    ], NULL) ELSE ARRAY[]::text[] END AS stall_reasons
  FROM base),
f AS (
  SELECT r.*,
    CASE WHEN stage NOT IN ('prospecting','contacted','proposal_sent','negotiating') THEN 'closed'
         WHEN cardinality(stall_reasons) > 0 THEN 'stalled'
         WHEN days_in_stage > max_days_won THEN 'at_risk'
         ELSE 'on_track' END AS alert
  FROM r)
SELECT coalesce(jsonb_agg(
  (to_jsonb(f) - 'stall_reasons' - 'max_days_won' - 'remaining_days_to_close') || jsonb_build_object(
    'alert_reasons', CASE
       WHEN f.alert = 'stalled' THEN to_jsonb(f.stall_reasons)
       WHEN f.alert = 'at_risk' THEN jsonb_build_array(format('%s days in %s vs max %s for won deals', round(f.days_in_stage), f.stage, f.max_days_won::int))
       ELSE '[]'::jsonb END,
    'stage_max_days_won', f.max_days_won)
  ORDER BY f.opportunity_id), '[]'::jsonb) FROM f
$$;

CREATE OR REPLACE FUNCTION unworked_qualified(p date) RETURNS jsonb LANGUAGE sql STABLE AS $$
WITH fq AS (SELECT brand_id, min(effective_at) AS qualified_at FROM qualification_history
            WHERE qualification_status='qualified' AND effective_at < cf_cutoff(p) GROUP BY brand_id),
rows AS (
  SELECT q.brand_id, b.brand_name, b.industry, q.sponsor_campaign_id, c.campaign_name, c.channel,
         channel_group(c.channel) AS channel_group, tm.owner_name AS brand_owner, fq.qualified_at,
         days_between(fq.qualified_at, cf_eod(p)) AS days_since_qualified,
         days_between(fq.qualified_at, cf_eod(p)) > cfg('qualified_to_opp_max_days') AS overdue,
         (SELECT count(*) FROM tasks t WHERE t.related_type='brand' AND t.related_id=q.brand_id
            AND t.status IN ('todo','in_progress')) AS open_tasks
  FROM qual_asof(p) q JOIN brands b USING (brand_id) JOIN fq USING (brand_id)
  LEFT JOIN sponsor_campaigns c ON c.sponsor_campaign_id=q.sponsor_campaign_id
  LEFT JOIN team tm ON tm.owner_id=b.owner_id
  WHERE q.qualification_status='qualified'
    AND q.brand_id NOT IN (SELECT brand_id FROM opportunities WHERE created_at < cf_cutoff(p)))
SELECT coalesce(jsonb_agg(to_jsonb(rows) ORDER BY qualified_at, brand_id), '[]'::jsonb) FROM rows
$$;

CREATE OR REPLACE FUNCTION stage_durations(p date) RETURNS jsonb LANGUAGE sql STABLE AS $$
WITH firsts AS (SELECT opportunity_id, stage, min(effective_at) AS t FROM opportunity_history
                WHERE effective_at < cf_cutoff(p) GROUP BY 1,2),
won AS (SELECT DISTINCT opportunity_id FROM firsts WHERE stage='partner_confirmed'),
pairs AS (SELECT * FROM (VALUES ('prospecting','contacted',1),('contacted','proposal_sent',2),
                                 ('proposal_sent','negotiating',3),('negotiating','partner_confirmed',4)) v(a,b,ord)),
d AS (SELECT pr.a, pr.b, pr.ord, days_between(fa.t, fb.t) AS days
      FROM pairs pr JOIN won w ON true
      JOIN firsts fa ON fa.opportunity_id=w.opportunity_id AND fa.stage=pr.a
      JOIN firsts fb ON fb.opportunity_id=w.opportunity_id AND fb.stage=pr.b),
agg AS (SELECT a AS "from", b AS "to", ord, count(*) AS won_deals, min(days) AS min_days,
               percentile_cont(0.5) WITHIN GROUP (ORDER BY days) AS median_days, max(days) AS max_days
        FROM d GROUP BY a, b, ord)
SELECT coalesce(jsonb_agg(to_jsonb(agg) - 'ord' ORDER BY ord), '[]'::jsonb) FROM agg
$$;

CREATE OR REPLACE FUNCTION breakdown(p date, by_dim text) RETURNS jsonb LANGUAGE sql STABLE AS $$
WITH rows AS (
  SELECT CASE by_dim WHEN 'owner' THEN tm.owner_name WHEN 'industry' THEN b.industry
                     WHEN 'channel_group' THEN channel_group(c.channel) WHEN 'campaign' THEN c.campaign_name
                     WHEN 'support_type' THEN o.support_type END AS key,
    count(*) AS opportunities,
    count(*) FILTER (WHERE stage='partner_confirmed') AS confirmed,
    count(*) FILTER (WHERE stage IN ('prospecting','contacted','proposal_sent','negotiating')) AS open,
    count(*) FILTER (WHERE stage IN ('lost','withdrawn')) AS lost_or_withdrawn,
    coalesce(sum(confirmed_value_inr) FILTER (WHERE stage='partner_confirmed'),0) AS confirmed_value_inr,
    coalesce(sum(confirmed_value_inr) FILTER (WHERE stage='partner_confirmed' AND support_type='cash'),0) AS confirmed_cash_value_inr,
    coalesce(sum(proposed_value_inr) FILTER (WHERE stage IN ('prospecting','contacted','proposal_sent','negotiating')),0) AS open_pipeline_value_inr
  FROM opps_asof(p) o JOIN brands b USING (brand_id)
  LEFT JOIN team tm ON tm.owner_id=o.owner_id
  LEFT JOIN sponsor_campaigns c ON c.sponsor_campaign_id=o.sponsor_campaign_id
  GROUP BY 1)
SELECT coalesce(jsonb_agg(jsonb_build_object('dimension', by_dim) || to_jsonb(rows) ORDER BY confirmed_value_inr DESC, key), '[]'::jsonb) FROM rows
$$;

CREATE OR REPLACE FUNCTION timeseries(p_start date, p_end date, p_step int DEFAULT 7) RETURNS jsonb LANGUAGE sql STABLE AS $$
SELECT coalesce(jsonb_agg(jsonb_build_object(
   'as_of', to_char(d,'YYYY-MM-DD'),
   'qualified_brands', k->'qualified_brands', 'qualified_brands_goal', k->'qualified_brands_goal',
   'confirmed_partnerships', k->'confirmed_partnerships', 'confirmed_partnerships_goal', k->'confirmed_partnerships_goal',
   'confirmed_cash_value_inr', k->'confirmed_cash_value_inr', 'open_pipeline_value_inr', k->'open_pipeline_value_inr',
   'cash_collected_inr', k->'cash_collected_inr') ORDER BY d), '[]'::jsonb)
FROM (SELECT d, kpis(d) AS k FROM (
        SELECT d::date AS d FROM generate_series(p_start, p_end, make_interval(days => p_step)) d
        UNION SELECT p_end) ds) s
$$;

-- ---------------------------------------------------------------- cash layer
CREATE OR REPLACE FUNCTION cash_summary(p date) RETURNS jsonb LANGUAGE sql STABLE AS $$
WITH fest AS (SELECT event_starts_at AS f FROM event LIMIT 1),
conf AS (SELECT * FROM opps_asof(p) WHERE stage='partner_confirmed' AND support_type='cash'),
pm AS (SELECT pm.*, i.opportunity_id FROM payments pm JOIN invoices i USING (invoice_id) WHERE pm.received_at < cf_cutoff(p)),
inv AS (SELECT i.*, coalesce((SELECT sum(amount_inr) FROM pm WHERE pm.invoice_id=i.invoice_id),0) AS paid
        FROM invoices i WHERE i.issued_at < cf_cutoff(p) AND i.status <> 'void'),
per_deal AS (
  SELECT c.opportunity_id, c.opportunity_name, c.confirmed_value_inr,
         coalesce((SELECT sum(amount_inr) FROM inv WHERE inv.opportunity_id=c.opportunity_id),0) AS invoiced_inr,
         coalesce((SELECT sum(amount_inr) FROM pm, fest WHERE pm.opportunity_id=c.opportunity_id AND pm.received_at < fest.f),0) AS collected_before_festival_inr,
         coalesce((SELECT sum(amount_inr) FROM pm WHERE pm.opportunity_id=c.opportunity_id),0) AS collected_total_inr,
         (SELECT min(effective_at) FROM opportunity_history h WHERE h.opportunity_id=c.opportunity_id AND h.stage='partner_confirmed'
            AND h.effective_at < cf_cutoff(p)) AS confirmed_at
  FROM conf c),
-- Deals no longer confirmed at the snapshot (withdrawn/lost) that still hold receipts: refund or dispute risk.
receipts_on_unconfirmed AS (
  SELECT o.opportunity_id, o.opportunity_name, o.stage, sum(pm.amount_inr) AS received_inr
  FROM pm JOIN opps_asof(p) o USING (opportunity_id)
  WHERE o.stage <> 'partner_confirmed' GROUP BY 1,2,3)
SELECT jsonb_build_object(
  'as_of', to_char(p,'YYYY-MM-DD'),
  'festival_starts_at', (SELECT f FROM fest),
  'confirmed_cash_deals', (SELECT count(*) FROM per_deal),
  'confirmed_cash_value_inr', (SELECT coalesce(sum(confirmed_value_inr),0) FROM per_deal),
  'invoiced_inr', (SELECT coalesce(sum(amount_inr),0) FROM inv),
  'collected_before_festival_inr', (SELECT coalesce(sum(amount_inr),0) FROM pm, fest WHERE pm.received_at < fest.f),
  'collected_before_festival_recorded_inr', (SELECT coalesce(sum(amount_inr),0) FROM pm, fest WHERE pm.received_at < fest.f AND pm.source='app'),
  'collected_before_festival_simulated_inr', (SELECT coalesce(sum(amount_inr),0) FROM pm, fest WHERE pm.received_at < fest.f AND pm.source='simulated'),
  'collected_after_festival_inr', (SELECT coalesce(sum(amount_inr),0) FROM pm, fest WHERE pm.received_at >= fest.f),
  'collected_total_inr', (SELECT coalesce(sum(amount_inr),0) FROM pm),
  'outstanding_inr', (SELECT coalesce(sum(amount_inr - paid),0) FROM inv),
  'overdue_inr', (SELECT coalesce(sum(amount_inr - paid),0) FROM inv WHERE due_at < cf_cutoff(p) AND paid < amount_inr),
  'uninvoiced_confirmed_inr', (SELECT coalesce(sum(greatest(confirmed_value_inr - invoiced_inr,0)),0) FROM per_deal),
  'deals_without_invoice', (SELECT count(*) FROM per_deal WHERE invoiced_inr = 0),
  'any_payment_records', EXISTS(SELECT 1 FROM pm),
  'receipts_on_unconfirmed_deals', (SELECT coalesce(jsonb_agg(to_jsonb(r)), '[]'::jsonb) FROM receipts_on_unconfirmed r),
  'note', 'Historical source has no invoices or receipts. Collected figures count only receipts dated on or before the snapshot; the objective counts receipts before the festival opened. Each receipt is labelled recorded (app) or simulated (demo).',
  'deals', (SELECT coalesce(jsonb_agg(to_jsonb(per_deal) ORDER BY confirmed_at), '[]'::jsonb) FROM per_deal),
  'collection_timing', (
    WITH t AS (
      SELECT inv.invoice_id, inv.amount_inr, inv.paid, inv.promised_pay_date,
        days_between(inv.issued_at, coalesce(pd.confirmed_at, inv.issued_at)) * -1 AS confirm_to_invoice_days,
        CASE WHEN inv.paid >= inv.amount_inr THEN
          days_between((SELECT max(pm.received_at) FROM pm WHERE pm.invoice_id = inv.invoice_id), inv.issued_at) * -1 END AS days_to_pay,
        days_between(cf_cutoff(p), inv.issued_at) * -1 AS age_days,
        (SELECT max(pm.received_at) FROM pm WHERE pm.invoice_id = inv.invoice_id) AS last_paid_at
      FROM inv LEFT JOIN per_deal pd USING (opportunity_id))
    SELECT jsonb_build_object(
      'invoices', count(*),
      'paid_in_full', count(days_to_pay),
      'open', count(*) FILTER (WHERE days_to_pay IS NULL),
      'median_confirm_to_invoice_days', round((percentile_cont(0.5) WITHIN GROUP (ORDER BY confirm_to_invoice_days))::numeric, 1),
      'median_invoice_to_payment_days_paid_only', round((percentile_cont(0.5) WITHIN GROUP (ORDER BY days_to_pay))::numeric, 1),
      -- Counting open invoices at their current age avoids the bias of measuring only invoices already paid.
      'median_days_to_pay_counting_open', round((percentile_cont(0.5) WITHIN GROUP (ORDER BY coalesce(days_to_pay, age_days)))::numeric, 1),
      'median_open_invoice_age_days', round((percentile_cont(0.5) WITHIN GROUP (ORDER BY age_days) FILTER (WHERE days_to_pay IS NULL))::numeric, 1),
      'oldest_open_invoice_age_days', round(max(age_days) FILTER (WHERE days_to_pay IS NULL)::numeric, 1),
      -- Slide 3's S2 gate: of invoices issued at least 27 days before the snapshot (a mature cohort), the share paid in full within 27 days.
      'mature_invoices_27d', count(*) FILTER (WHERE age_days >= 27),
      'paid_within_27d', count(*) FILTER (WHERE age_days >= 27 AND days_to_pay IS NOT NULL AND days_to_pay <= 27),
      'share_paid_within_27d', round((count(*) FILTER (WHERE age_days >= 27 AND days_to_pay IS NOT NULL AND days_to_pay <= 27))::numeric
                                     / nullif(count(*) FILTER (WHERE age_days >= 27), 0), 3),
      'with_promised_pay_date', count(promised_pay_date),
      'share_with_promised_pay_date', round(count(promised_pay_date)::numeric / nullif(count(*),0), 3),
      'missed_promises', count(*) FILTER (WHERE promised_pay_date IS NOT NULL AND cf_cutoff(promised_pay_date) <= cf_cutoff(p)
                                              AND (days_to_pay IS NULL OR last_paid_at >= cf_cutoff(promised_pay_date))),
      'note', 'Days are measured as of the snapshot. Open invoices count at their current age, which understates their final time to pay.')
    FROM t)
)
$$;

-- ---------------------------------------------------------------- resources
CREATE OR REPLACE FUNCTION resource_summary() RETURNS jsonb LANGUAGE sql STABLE AS $$
WITH lines AS (SELECT b.*, s.name AS strategy_name FROM budget_lines b LEFT JOIN strategies s USING (strategy_id)),
alloc AS (SELECT a.*, t.owner_name FROM team_allocations a JOIN team t USING (owner_id)),
people AS (SELECT t.owner_id, t.owner_name, t.role, t.hours_per_week, t.source,
                  coalesce((SELECT sum(hours_per_week) FROM team_allocations a WHERE a.owner_id=t.owner_id),0) AS allocated
           FROM team t)
SELECT jsonb_build_object(
  'approved_budget_inr', (SELECT value FROM app_config WHERE key='acquisition_budget_inr'),
  'planned_inr', (SELECT coalesce(sum(planned_inr),0) FROM lines),
  'committed_inr', (SELECT coalesce(sum(committed_inr),0) FROM lines),
  'spent_inr', (SELECT coalesce(sum(spent_inr),0) FROM lines),
  'unallocated_inr', (SELECT value FROM app_config WHERE key='acquisition_budget_inr') - (SELECT coalesce(sum(planned_inr),0) FROM lines),
  'available_inr', (SELECT value FROM app_config WHERE key='acquisition_budget_inr') - (SELECT coalesce(sum(committed_inr + spent_inr),0) FROM lines),
  'lines', (SELECT coalesce(jsonb_agg(to_jsonb(lines) ORDER BY line_id), '[]'::jsonb) FROM lines),
  'by_strategy', (SELECT coalesce(jsonb_agg(x ORDER BY x->>'sort_order'), '[]'::jsonb) FROM (
      SELECT jsonb_build_object('strategy_id', s.strategy_id, 'name', s.name, 'sort_order', s.sort_order,
        'planned_inr', coalesce((SELECT sum(planned_inr) FROM budget_lines b WHERE b.strategy_id=s.strategy_id),0),
        'committed_inr', coalesce((SELECT sum(committed_inr) FROM budget_lines b WHERE b.strategy_id=s.strategy_id),0),
        'spent_inr', coalesce((SELECT sum(spent_inr) FROM budget_lines b WHERE b.strategy_id=s.strategy_id),0),
        'hours_per_week', coalesce((SELECT sum(hours_per_week) FROM team_allocations a WHERE a.strategy_id=s.strategy_id),0)) AS x
      FROM strategies s) q),
  'team', (SELECT coalesce(jsonb_agg(to_jsonb(people) || jsonb_build_object('over_allocated', allocated > hours_per_week) ORDER BY owner_name), '[]'::jsonb) FROM people),
  'allocations', (SELECT coalesce(jsonb_agg(to_jsonb(alloc)), '[]'::jsonb) FROM alloc),
  'hours_available_per_week', (SELECT coalesce(sum(hours_per_week),0) FROM team),
  'hours_allocated_per_week', (SELECT coalesce(sum(hours_per_week),0) FROM team_allocations),
  'note', 'Budget lines and team-hours are planning assumptions entered in the app; the source data has no costs or hours.'
)
$$;

-- ---------------------------------------------------------------- tasks & coverage
CREATE OR REPLACE FUNCTION task_summary(p date) RETURNS jsonb LANGUAGE sql STABLE AS $$
SELECT jsonb_build_object(
  'open', (SELECT count(*) FROM tasks WHERE status IN ('todo','in_progress')),
  'overdue', (SELECT count(*) FROM tasks WHERE status IN ('todo','in_progress') AND due_date < p),
  'done', (SELECT count(*) FROM tasks WHERE status='done'),
  'by_owner', (SELECT coalesce(jsonb_agg(x), '[]'::jsonb) FROM (
      SELECT coalesce(tm.owner_name,'Unassigned') AS owner, count(*) FILTER (WHERE t.status IN ('todo','in_progress')) AS open,
             count(*) FILTER (WHERE t.status IN ('todo','in_progress') AND t.due_date < p) AS overdue
      FROM tasks t LEFT JOIN team tm ON tm.owner_id=t.owner_id GROUP BY 1 ORDER BY 1) x))
$$;

CREATE OR REPLACE FUNCTION data_coverage() RETURNS jsonb LANGUAGE sql IMMUTABLE AS $$
SELECT jsonb_build_object(
  'not_in_source', jsonb_build_object(
     'cash_collected', 'The source data has no payment or bank-receipt records; confirmed value is not cash received.',
     'costs', 'The source data has no acquisition cost, spend or team-hours records.',
     'loss_reasons', 'Opportunity history records that a deal was lost, but not why.',
     'package_or_tier', 'Deals carry a value and cash/in-kind type, not a sponsorship package or deliverables.',
     'causality', 'Campaign association is observational; the data cannot prove a channel caused a deal.'),
  'available', jsonb_build_array('brands and industries','contacts and job titles','acquisition campaigns',
     'outreach events and responses','brand qualification history','opportunities and stage history with proposed/confirmed value',
     'cash vs in-kind type','targets over time','sponsor-to-attendee-campaign activations',
     'tasks, campaign decisions, invoices and payments entered in the app'))
$$;

-- ---------------------------------------------------------------- forecast calibration
-- Everything the forecast engine learns from the data, computed live so changed data recalibrates it.
-- Days are relative to the festival opening (negative = before). Warm channels only: cold outreach
-- produced no surviving deal and is modelled as a capped experiment, not a revenue source.
-- Calibration for the forecast. By default it reads ONLY the supplied 2025 dataset, so edits made in the app
-- cannot move the benchmark; p_include_app => true recalibrates on the data including app edits.
DROP FUNCTION IF EXISTS forecast_calibration();
CREATE OR REPLACE FUNCTION forecast_calibration(p_include_app boolean DEFAULT false) RETURNS jsonb LANGUAGE sql STABLE AS $$
WITH fest AS (SELECT event_starts_at AS f FROM event LIMIT 1),
d_end AS (SELECT default_as_of() AS p),
warm_first AS (
  SELECT i.brand_id, min(i.occurred_at) AS t,
         (array_agg(c.channel ORDER BY i.occurred_at))[1] AS channel
  FROM interactions i JOIN sponsor_campaigns c USING (sponsor_campaign_id)
  WHERE c.channel IN ('introduction','web_inbound') AND i.event_type IN ('introduction_received','web_inbound')
    AND (p_include_app OR (i.source = 'historical' AND c.source = 'historical'))
  GROUP BY i.brand_id),
q AS (SELECT * FROM qual_asof_src((SELECT p FROM d_end), NOT p_include_app)),
oall AS (SELECT * FROM opps_asof_src((SELECT p FROM d_end), NOT p_include_app)),
o AS (SELECT o.* FROM oall o JOIN sponsor_campaigns c USING (sponsor_campaign_id)
      WHERE c.channel IN ('introduction','web_inbound')),
brand AS (
  SELECT w.brand_id, w.channel, days_between((SELECT f FROM fest), w.t) AS d,
         (q.qualification_status = 'qualified') AS qualified,
         EXISTS (SELECT 1 FROM o WHERE o.brand_id = w.brand_id) AS worked,
         EXISTS (SELECT 1 FROM o WHERE o.brand_id = w.brand_id AND o.stage='partner_confirmed' AND o.support_type='cash') AS cash_win,
         EXISTS (SELECT 1 FROM o WHERE o.brand_id = w.brand_id AND o.stage='partner_confirmed' AND o.support_type='in_kind') AS inkind_win
  FROM warm_first w LEFT JOIN q USING (brand_id)),
win_cutoff AS (SELECT max(d) AS d FROM brand WHERE cash_win),
inwin AS (SELECT b.* FROM brand b, win_cutoff wc WHERE b.d <= wc.d),
won AS (  -- timing of each surviving cash win
  SELECT b.brand_id, b.d AS touch_d,
    (SELECT days_between((SELECT f FROM fest), min(h.effective_at)) FROM qualification_history h WHERE h.brand_id=b.brand_id AND h.qualification_status='qualified'
       AND (p_include_app OR h.source = 'historical')) AS qual_d,
    (SELECT days_between((SELECT f FROM fest), min(op.created_at)) FROM o op WHERE op.brand_id=b.brand_id) AS opp_d,
    (SELECT days_between((SELECT f FROM fest), min(h.effective_at)) FROM opportunity_history h JOIN o op USING (opportunity_id)
       WHERE op.brand_id=b.brand_id AND op.support_type='cash' AND op.stage='partner_confirmed' AND h.stage='partner_confirmed'
         AND (p_include_app OR h.source = 'historical')) AS conf_d
  FROM brand b WHERE b.cash_win),
cashv AS (SELECT confirmed_value_inr AS v FROM oall WHERE stage='partner_confirmed' AND support_type='cash'),
ch AS (
  SELECT channel,
    jsonb_build_object(
      'arrival_days', (SELECT jsonb_agg(b.d ORDER BY b.d) FROM brand b WHERE b.channel = x.channel),
      'brands', (SELECT count(*) FROM brand b WHERE b.channel = x.channel),
      'brands_in_window', (SELECT count(*) FROM inwin b WHERE b.channel = x.channel),
      'p_qualified', (SELECT round(avg(qualified::int), 4) FROM inwin b WHERE b.channel = x.channel),
      'p_worked_given_qualified', (SELECT round(sum((worked AND qualified)::int)::numeric / nullif(sum(qualified::int),0), 4) FROM inwin b WHERE b.channel = x.channel),
      'p_cash_given_worked', (SELECT round(sum(cash_win::int)::numeric / nullif(sum(worked::int),0), 4) FROM inwin b WHERE b.channel = x.channel),
      'p_inkind_given_worked', (SELECT round(sum(inkind_win::int)::numeric / nullif(sum(worked::int),0), 4) FROM inwin b WHERE b.channel = x.channel),
      'unworked_qualified', (SELECT count(*) FROM inwin b WHERE b.channel = x.channel AND qualified AND NOT worked)
    ) AS j
  FROM (SELECT DISTINCT channel FROM brand) x)
SELECT jsonb_build_object(
  'calibration_mode', CASE WHEN p_include_app THEN 'including app edits' ELSE 'original 2025 dataset' END,
  'festival_starts_at', (SELECT f FROM fest),
  'history_start_day', days_between((SELECT f FROM fest), (SELECT history_start::timestamp AT TIME ZONE 'Asia/Kolkata' FROM event LIMIT 1)),
  'channels', (SELECT jsonb_object_agg(channel, j) FROM ch),
  'first_touch_min_day', (SELECT min(d) FROM brand),
  'first_touch_max_day', (SELECT max(d) FROM brand),
  'last_winning_touch_day', (SELECT d FROM win_cutoff),
  'confirmation_deadline_day', (SELECT max(conf_d) FROM won),
  'durations', jsonb_build_object(
     'touch_to_qualified', (SELECT jsonb_agg(greatest(qual_d - touch_d, 0) ORDER BY qual_d - touch_d) FROM won WHERE qual_d IS NOT NULL),
     'qualified_to_opportunity', (SELECT jsonb_agg(greatest(opp_d - qual_d, 0) ORDER BY opp_d - qual_d) FROM won WHERE qual_d IS NOT NULL),
     'opportunity_to_confirmed', (SELECT jsonb_agg(greatest(conf_d - opp_d, 0) ORDER BY conf_d - opp_d) FROM won)),
  'cash_values_inr', (SELECT jsonb_agg(v ORDER BY v) FROM cashv),
  'historical', jsonb_build_object(
     'cash_deals', (SELECT count(*) FROM cashv), 'cash_value_inr', (SELECT coalesce(sum(v),0) FROM cashv),
     'warm_cash_deals', (SELECT count(*) FROM brand WHERE cash_win),
     'confirmation_days', (SELECT jsonb_agg(conf_d ORDER BY conf_d) FROM won),
     'cash_wins', (SELECT jsonb_agg(jsonb_build_object('opportunity_id', op.opportunity_id, 'confirmed_day', days_between((SELECT f FROM fest),
                     (SELECT min(h.effective_at) FROM opportunity_history h WHERE h.opportunity_id=op.opportunity_id AND h.stage='partner_confirmed'
                       AND (p_include_app OR h.source = 'historical'))),
                     'value_inr', op.confirmed_value_inr) ORDER BY op.opportunity_id)
                   FROM oall op WHERE op.stage='partner_confirmed' AND op.support_type='cash'))
)
$$;


-- ---------------------------------------------------------------- package fill (Slide 3 rule)
-- Expected fill per tier = (confirmed cash deals in the tier + sum of each open deal's chance of closing) / capacity.
-- A deal's tier is the one set on it, else the most expensive package its value covers (confirmed value, else proposed).
-- Chance of closing: of cash deals in the same channel group that had reached the deal's stage and had CLOSED by the
-- snapshot, the share confirmed, smoothed as (won + 1) / (closed + 2). Only outcomes known at the snapshot are used.
CREATE OR REPLACE FUNCTION package_fill(p date) RETURNS jsonb LANGUAGE sql STABLE AS $$
WITH pk AS (SELECT * FROM packages),
oo AS (
  SELECT o.*, channel_group(c.channel) AS grp, op.proposed_tier,
    coalesce(op.proposed_tier, (SELECT tier_id FROM pk WHERE pk.price_inr <= coalesce(nullif(o.confirmed_value_inr,0), o.proposed_value_inr)
                                ORDER BY pk.price_inr DESC LIMIT 1)) AS tier,
    (op.proposed_tier IS NULL) AS inferred
  FROM opps_asof(p) o JOIN opportunities op USING (opportunity_id) LEFT JOIN sponsor_campaigns c ON c.sponsor_campaign_id = o.sponsor_campaign_id
  WHERE o.support_type = 'cash'),
reached AS (SELECT DISTINCT h.opportunity_id, h.stage FROM opportunity_history h WHERE h.effective_at < cf_cutoff(p)),
closed AS (SELECT oo.opportunity_id, oo.grp, (oo.stage = 'partner_confirmed') AS won FROM oo WHERE oo.stage IN ('partner_confirmed','lost','withdrawn')),
rates AS (
  SELECT c.grp, r.stage, count(*) AS closed_n, count(*) FILTER (WHERE c.won) AS won_n,
         (count(*) FILTER (WHERE c.won) + 1)::numeric / (count(*) + 2) AS p_close
  FROM closed c JOIN reached r USING (opportunity_id)
  WHERE r.stage IN ('prospecting','contacted','proposal_sent','negotiating') GROUP BY 1,2),
open_deals AS (
  SELECT oo.*, coalesce(r.p_close, 0.5) AS p_close, coalesce(r.closed_n, 0) AS basis_n
  FROM oo LEFT JOIN rates r ON r.grp = oo.grp AND r.stage = oo.stage
  WHERE oo.stage IN ('prospecting','contacted','proposal_sent','negotiating')),
per_tier AS (
  SELECT pk.tier_id, pk.label, pk.capacity, pk.price_inr, pk.sort_order,
    (SELECT count(*) FROM oo WHERE oo.tier = pk.tier_id AND oo.stage = 'partner_confirmed') AS confirmed,
    (SELECT coalesce(sum(p_close),0) FROM open_deals d WHERE d.tier = pk.tier_id) AS expected_pipeline,
    (SELECT count(*) FROM open_deals d WHERE d.tier = pk.tier_id) AS open_deals
  FROM pk)
SELECT jsonb_build_object(
  'as_of', to_char(p,'YYYY-MM-DD'),
  'tiers', (SELECT jsonb_agg(jsonb_build_object(
      'tier_id', tier_id, 'label', label, 'capacity', capacity, 'price_inr', price_inr,
      'confirmed', confirmed, 'open_deals', open_deals, 'expected_pipeline', round(expected_pipeline, 2),
      'remaining_slots', greatest(capacity - confirmed, 0),
      'expected_fill', CASE WHEN capacity > 0 THEN round((confirmed + expected_pipeline) / capacity, 3) END,
      'status', CASE WHEN confirmed >= capacity THEN 'sold_out'
                     WHEN capacity > 0 AND (confirmed + expected_pipeline) / capacity >= 0.9 THEN 'over_90'
                     WHEN capacity > 0 AND (confirmed + expected_pipeline) / capacity >= 0.7 THEN 'from_70_to_90'
                     ELSE 'under_70' END,
      'action', CASE WHEN confirmed >= capacity THEN 'Sold out: offer another available tier or waitlist the sponsor'
                     WHEN capacity > 0 AND (confirmed + expected_pipeline) / capacity >= 0.9 THEN 'Prioritise sponsors likely to pay early; prepare alternatives'
                     WHEN capacity > 0 AND (confirmed + expected_pipeline) / capacity >= 0.7 THEN 'Match sponsor budgets to this tier carefully'
                     ELSE 'Keep selling standard packages' END,
      'over_capacity', confirmed > capacity
    ) ORDER BY sort_order) FROM per_tier),
  'total', jsonb_build_object('capacity', (SELECT sum(capacity) FROM pk), 'confirmed', (SELECT sum(confirmed) FROM per_tier),
      'expected', round((SELECT sum(confirmed + expected_pipeline) FROM per_tier), 2)),
  'deals_with_tier_set', (SELECT count(*) FROM oo WHERE NOT inferred),
  'deals_with_tier_inferred', (SELECT count(*) FROM oo WHERE inferred AND tier IS NOT NULL),
  'deals_below_cheapest_package', (SELECT count(*) FROM oo WHERE tier IS NULL),
  'confirmed_in_kind', (SELECT count(*) FROM opps_asof(p) WHERE support_type = 'in_kind' AND stage = 'partner_confirmed'),
  'deals', (SELECT coalesce(jsonb_agg(jsonb_build_object('opportunity_id', oo.opportunity_id, 'tier', oo.tier, 'tier_set', NOT oo.inferred,
              'stage', oo.stage, 'p_close', (SELECT round(d.p_close, 3) FROM open_deals d WHERE d.opportunity_id = oo.opportunity_id))
              ORDER BY oo.opportunity_id), '[]'::jsonb) FROM oo WHERE oo.stage NOT IN ('lost','withdrawn')),
  'close_rates', (SELECT coalesce(jsonb_agg(jsonb_build_object('channel_group', grp, 'stage', stage, 'closed', closed_n, 'won', won_n,
                    'p_close', round(p_close, 3)) ORDER BY grp, stage), '[]'::jsonb) FROM rates),
  'note', 'Expected fill is a forecast, not a reservation: a tier can be expected full while slots are still unsigned. Tiers are inferred from deal values when not set. Close rates use only deals closed by the snapshot; with none closed a stage counts 50%. In-kind deals take no package, except up to 2 unsold stalls by policy.'
)
$$;

CREATE OR REPLACE FUNCTION plan_settings_get() RETURNS jsonb LANGUAGE sql STABLE AS $$
  SELECT coalesce((SELECT jsonb_build_object('params', params, 'updated_at', updated_at, 'updated_by', updated_by) FROM plan_settings WHERE id = 1),
                  'null'::jsonb)
$$;

CREATE OR REPLACE FUNCTION packages_list() RETURNS jsonb LANGUAGE sql STABLE AS $$
  SELECT coalesce(jsonb_agg(to_jsonb(p) ORDER BY sort_order), '[]'::jsonb) FROM packages p
$$;

-- ===================== db/003_app.sql
-- Write-side functions used by the product and (for tasks/decisions) the copilot.
-- Edits to histories are appended as NEW versions (source='app') timestamped on the chosen
-- operating date at the current IST time of day, so as-of snapshots stay consistent.

CREATE SEQUENCE app_id_seq START 1;

CREATE OR REPLACE FUNCTION app_ts(p date) RETURNS timestamptz LANGUAGE sql VOLATILE AS $$
  SELECT (p + (now() AT TIME ZONE 'Asia/Kolkata')::time) AT TIME ZONE 'Asia/Kolkata'
$$;

CREATE OR REPLACE FUNCTION app_new_id(prefix text) RETURNS text LANGUAGE sql VOLATILE AS $$
  SELECT prefix || '-APP' || lpad(nextval('app_id_seq')::text, 5, '0')
$$;

CREATE OR REPLACE FUNCTION app_log(p_actor text, p_action text, p_type text, p_id text, p_detail jsonb)
RETURNS void LANGUAGE sql AS $$
  INSERT INTO activity_log(actor, action, entity_type, entity_id, detail) VALUES (p_actor, p_action, p_type, p_id, p_detail)
$$;

-- ---------------------------------------------------------------- opportunities
CREATE OR REPLACE FUNCTION app_set_opportunity_stage(
  p_opportunity_id text, p_stage text, p_date date,
  p_proposed_value bigint DEFAULT NULL, p_confirmed_value bigint DEFAULT NULL,
  p_actor text DEFAULT 'user', p_note text DEFAULT NULL
) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE cur record; ts timestamptz := app_ts(p_date); hid text; later int; prop bigint; conf bigint;
BEGIN
  SELECT * INTO cur FROM opps_asof(p_date) WHERE opportunity_id = p_opportunity_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Opportunity % does not exist (or has no version) as of %', p_opportunity_id, p_date;
  END IF;
  IF p_stage NOT IN ('prospecting','contacted','proposal_sent','negotiating','partner_confirmed','lost','withdrawn') THEN
    RAISE EXCEPTION 'Invalid stage %', p_stage;
  END IF;
  prop := coalesce(p_proposed_value, cur.proposed_value_inr);
  IF prop IS NULL OR prop <= 0 THEN RAISE EXCEPTION 'Proposed value must be positive'; END IF;
  conf := CASE WHEN p_stage = 'partner_confirmed' THEN coalesce(p_confirmed_value, prop) ELSE 0 END;
  IF p_stage = 'partner_confirmed' AND conf <= 0 THEN RAISE EXCEPTION 'Confirmed value must be positive'; END IF;
  hid := app_new_id('OH');
  INSERT INTO opportunity_history(history_id, opportunity_id, brand_id, owner_id, stage, proposed_value_inr,
                                  confirmed_value_inr, effective_at, note, source)
  VALUES (hid, p_opportunity_id, cur.brand_id, cur.owner_id, p_stage, prop, conf, ts, p_note, 'app');
  SELECT count(*) INTO later FROM opportunity_history WHERE opportunity_id = p_opportunity_id AND effective_at > ts;
  PERFORM app_log(p_actor, 'set_opportunity_stage', 'opportunity', p_opportunity_id,
    jsonb_build_object('from', cur.stage, 'to', p_stage, 'proposed', prop, 'confirmed', conf, 'effective_at', ts, 'note', p_note));
  RETURN jsonb_build_object('history_id', hid, 'opportunity_id', p_opportunity_id, 'from_stage', cur.stage,
    'to_stage', p_stage, 'effective_at', ts,
    'warning', CASE WHEN later > 0 THEN format('%s later recorded version(s) exist after this date; snapshots after them will still show the later version.', later) END);
END $$;

CREATE OR REPLACE FUNCTION app_create_opportunity(
  p_brand_id text, p_sponsor_campaign_id text, p_support_type text, p_proposed_value bigint,
  p_owner_id text, p_date date, p_primary_contact_id text DEFAULT NULL, p_actor text DEFAULT 'user'
) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE oid text := app_new_id('O'); ts timestamptz := app_ts(p_date); bname text; contact text;
BEGIN
  SELECT brand_name INTO bname FROM brands WHERE brand_id = p_brand_id;
  IF bname IS NULL THEN RAISE EXCEPTION 'Brand % not found', p_brand_id; END IF;
  IF p_proposed_value IS NULL OR p_proposed_value <= 0 THEN RAISE EXCEPTION 'Proposed value must be positive'; END IF;
  contact := coalesce(p_primary_contact_id, (SELECT contact_id FROM contacts WHERE brand_id = p_brand_id
                                             ORDER BY (job_title = 'Partnerships Manager') DESC, contact_id LIMIT 1));
  INSERT INTO opportunities(opportunity_id, opportunity_name, brand_id, primary_contact_id, sponsor_campaign_id,
                            support_type, created_at, source)
  VALUES (oid, bname || ' festival partnership', p_brand_id, contact, p_sponsor_campaign_id, p_support_type, ts, 'app');
  INSERT INTO opportunity_history(history_id, opportunity_id, brand_id, owner_id, stage, proposed_value_inr,
                                  confirmed_value_inr, effective_at, source)
  VALUES (app_new_id('OH'), oid, p_brand_id, p_owner_id, 'prospecting', p_proposed_value, 0, ts, 'app');
  PERFORM app_log(p_actor, 'create_opportunity', 'opportunity', oid,
    jsonb_build_object('brand_id', p_brand_id, 'campaign', p_sponsor_campaign_id, 'value', p_proposed_value, 'owner', p_owner_id));
  RETURN jsonb_build_object('opportunity_id', oid, 'brand', bname, 'created_at', ts);
END $$;

CREATE OR REPLACE FUNCTION app_set_qualification(
  p_brand_id text, p_status text, p_reason text, p_date date, p_actor text DEFAULT 'user'
) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE hid text := app_new_id('BQ'); ts timestamptz := app_ts(p_date); camp text;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM brands WHERE brand_id = p_brand_id) THEN RAISE EXCEPTION 'Brand % not found', p_brand_id; END IF;
  SELECT sponsor_campaign_id INTO camp FROM qual_asof(p_date) WHERE brand_id = p_brand_id;
  INSERT INTO qualification_history(history_id, brand_id, qualification_status, reason, sponsor_campaign_id, effective_at, source)
  VALUES (hid, p_brand_id, p_status, p_reason, camp, ts, 'app');
  PERFORM app_log(p_actor, 'set_qualification', 'brand', p_brand_id, jsonb_build_object('status', p_status, 'reason', p_reason));
  RETURN jsonb_build_object('history_id', hid, 'brand_id', p_brand_id, 'status', p_status, 'effective_at', ts);
END $$;

-- ---------------------------------------------------------------- tasks
CREATE OR REPLACE FUNCTION app_create_task(
  p_title text, p_description text DEFAULT NULL, p_owner_id text DEFAULT NULL, p_due_date date DEFAULT NULL,
  p_priority text DEFAULT 'medium', p_related_type text DEFAULT NULL, p_related_id text DEFAULT NULL,
  p_origin text DEFAULT 'manual', p_evidence text DEFAULT NULL, p_actor text DEFAULT 'user'
) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE t tasks;
BEGIN
  IF coalesce(trim(p_title), '') = '' THEN RAISE EXCEPTION 'Task title is required'; END IF;
  IF p_owner_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM team WHERE owner_id = p_owner_id) THEN
    RAISE EXCEPTION 'Unknown owner %', p_owner_id; END IF;
  INSERT INTO tasks(title, description, owner_id, due_date, priority, related_type, related_id, origin, evidence)
  VALUES (p_title, p_description, p_owner_id, p_due_date, p_priority, p_related_type, p_related_id, p_origin, p_evidence)
  RETURNING * INTO t;
  PERFORM app_log(p_actor, 'create_task', 'task', t.task_id::text, to_jsonb(t));
  RETURN to_jsonb(t);
END $$;

CREATE OR REPLACE FUNCTION app_update_task(p_task_id bigint, p_fields jsonb, p_actor text DEFAULT 'user')
RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE t tasks;
BEGIN
  IF jsonb_typeof(p_fields) = 'string' THEN p_fields := (p_fields #>> '{}')::jsonb; END IF;  -- tolerate double-encoded input
  UPDATE tasks SET
    title = coalesce(p_fields->>'title', title),
    description = CASE WHEN p_fields ? 'description' THEN p_fields->>'description' ELSE description END,
    owner_id = CASE WHEN p_fields ? 'owner_id' THEN nullif(p_fields->>'owner_id','') ELSE owner_id END,
    due_date = CASE WHEN p_fields ? 'due_date' THEN nullif(p_fields->>'due_date','')::date ELSE due_date END,
    priority = coalesce(p_fields->>'priority', priority),
    status = coalesce(p_fields->>'status', status),
    completed_at = CASE WHEN p_fields->>'status' = 'done' THEN now()
                        WHEN p_fields ? 'status' THEN NULL ELSE completed_at END,
    updated_at = now()
  WHERE task_id = p_task_id RETURNING * INTO t;
  IF NOT FOUND THEN RAISE EXCEPTION 'Task % not found', p_task_id; END IF;
  PERFORM app_log(p_actor, 'update_task', 'task', p_task_id::text, p_fields);
  RETURN to_jsonb(t);
END $$;

-- ---------------------------------------------------------------- campaigns & budget
CREATE OR REPLACE FUNCTION app_set_campaign_plan(
  p_campaign_id text, p_status text DEFAULT NULL, p_decision text DEFAULT NULL, p_rationale text DEFAULT NULL,
  p_budget_inr bigint DEFAULT NULL, p_actor text DEFAULT 'user'
) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE r campaign_plan;
BEGIN
  INSERT INTO campaign_plan(sponsor_campaign_id) VALUES (p_campaign_id) ON CONFLICT DO NOTHING;
  UPDATE campaign_plan SET status = coalesce(p_status, status), decision = coalesce(p_decision, decision),
         decision_rationale = coalesce(p_rationale, decision_rationale), budget_inr = coalesce(p_budget_inr, budget_inr),
         updated_at = now(), updated_by = p_actor
  WHERE sponsor_campaign_id = p_campaign_id RETURNING * INTO r;
  PERFORM app_log(p_actor, 'set_campaign_plan', 'campaign', p_campaign_id, to_jsonb(r));
  RETURN to_jsonb(r);
END $$;

-- ---------------------------------------------------------------- cash layer
-- Rules: invoice only a deal confirmed on the issue date; total invoiced <= confirmed value; no payment
-- before the invoice was issued, on a void invoice, or beyond the open balance. Row locks serialise
-- concurrent submissions so two payments cannot both pass the balance check.
DROP FUNCTION IF EXISTS app_create_invoice(text, bigint, date, date, text, text, text);
CREATE OR REPLACE FUNCTION app_create_invoice(
  p_opportunity_id text, p_amount bigint, p_issued date, p_due date, p_terms text DEFAULT NULL,
  p_source text DEFAULT 'app', p_actor text DEFAULT 'user', p_promised date DEFAULT NULL
) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE o record; already bigint; i invoices;
BEGIN
  PERFORM 1 FROM opportunities WHERE opportunity_id = p_opportunity_id FOR UPDATE;
  SELECT * INTO o FROM opps_asof(p_issued) WHERE opportunity_id = p_opportunity_id;
  IF NOT FOUND OR o.stage <> 'partner_confirmed' THEN
    RAISE EXCEPTION 'Opportunity % is not a confirmed partnership as of %', p_opportunity_id, p_issued; END IF;
  IF o.support_type <> 'cash' THEN RAISE EXCEPTION 'In-kind partnerships are not invoiced for cash'; END IF;
  IF p_amount IS NULL OR p_amount <= 0 THEN RAISE EXCEPTION 'Invoice amount must be positive'; END IF;
  IF p_due < p_issued THEN RAISE EXCEPTION 'Due date (%) is before the issue date (%)', p_due, p_issued; END IF;
  IF p_promised IS NOT NULL AND p_promised < p_issued THEN
    RAISE EXCEPTION 'Promised pay date (%) is before the issue date (%)', p_promised, p_issued; END IF;
  SELECT coalesce(sum(amount_inr),0) INTO already FROM invoices WHERE opportunity_id = p_opportunity_id AND status <> 'void';
  IF already + p_amount > o.confirmed_value_inr THEN
    RAISE EXCEPTION 'Invoices (%) would exceed confirmed value (%)', already + p_amount, o.confirmed_value_inr; END IF;
  INSERT INTO invoices(opportunity_id, amount_inr, issued_at, due_at, terms, source, promised_pay_date)
  VALUES (p_opportunity_id, p_amount, app_ts(p_issued), cf_eod(p_due), p_terms, p_source, p_promised) RETURNING * INTO i;
  PERFORM app_log(p_actor, 'create_invoice', 'invoice', i.invoice_id::text, to_jsonb(i));
  RETURN to_jsonb(i);
END $$;

-- Record (or change) the pay date a sponsor committed to.
CREATE OR REPLACE FUNCTION app_set_invoice_promise(p_invoice_id bigint, p_promised date, p_actor text DEFAULT 'user')
RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE i invoices;
BEGIN
  SELECT * INTO i FROM invoices WHERE invoice_id = p_invoice_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Invoice % not found', p_invoice_id; END IF;
  IF i.status = 'void' THEN RAISE EXCEPTION 'Invoice % is void', p_invoice_id; END IF;
  IF p_promised IS NOT NULL AND p_promised < (i.issued_at AT TIME ZONE 'Asia/Kolkata')::date THEN
    RAISE EXCEPTION 'Promised pay date (%) is before the issue date', p_promised; END IF;
  UPDATE invoices SET promised_pay_date = p_promised WHERE invoice_id = p_invoice_id RETURNING * INTO i;
  PERFORM app_log(p_actor, 'set_invoice_promise', 'invoice', p_invoice_id::text, jsonb_build_object('promised_pay_date', p_promised));
  RETURN to_jsonb(i);
END $$;

-- Set the package a deal is being sold against (NULL = infer from its value).
CREATE OR REPLACE FUNCTION app_set_opportunity_tier(p_opportunity_id text, p_tier_id text, p_actor text DEFAULT 'user')
RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE o opportunities;
BEGIN
  IF p_tier_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM packages WHERE tier_id = p_tier_id) THEN
    RAISE EXCEPTION 'Unknown package tier %', p_tier_id; END IF;
  UPDATE opportunities SET proposed_tier = p_tier_id WHERE opportunity_id = p_opportunity_id RETURNING * INTO o;
  IF NOT FOUND THEN RAISE EXCEPTION 'Opportunity % not found', p_opportunity_id; END IF;
  PERFORM app_log(p_actor, 'set_opportunity_tier', 'opportunity', p_opportunity_id, jsonb_build_object('tier', p_tier_id));
  RETURN to_jsonb(o);
END $$;

-- Save the Plan page's forecast settings (validated by the app before saving). NULL clears them.
CREATE OR REPLACE FUNCTION app_save_plan_settings(p_params jsonb, p_actor text DEFAULT 'user')
RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE r plan_settings;
BEGIN
  IF p_params IS NULL THEN
    DELETE FROM plan_settings;
    PERFORM app_log(p_actor, 'clear_plan_settings', 'plan_settings', '1', NULL);
    RETURN jsonb_build_object('cleared', true);
  END IF;
  IF jsonb_typeof(p_params) <> 'object' THEN RAISE EXCEPTION 'Plan settings must be a JSON object'; END IF;
  INSERT INTO plan_settings(id, params, updated_at, updated_by) VALUES (1, p_params, now(), p_actor)
  ON CONFLICT (id) DO UPDATE SET params = EXCLUDED.params, updated_at = now(), updated_by = EXCLUDED.updated_by
  RETURNING * INTO r;
  PERFORM app_log(p_actor, 'save_plan_settings', 'plan_settings', '1', p_params);
  RETURN to_jsonb(r);
END $$;

CREATE OR REPLACE FUNCTION app_record_payment(
  p_invoice_id bigint, p_amount bigint, p_received date, p_source text DEFAULT 'app', p_actor text DEFAULT 'user'
) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE i invoices; paid bigint; pm payments; ts timestamptz; fest timestamptz; stage_now text; notes text[] := ARRAY[]::text[];
BEGIN
  SELECT * INTO i FROM invoices WHERE invoice_id = p_invoice_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Invoice % not found', p_invoice_id; END IF;
  IF i.status = 'void' THEN RAISE EXCEPTION 'Invoice % is void; payments cannot be recorded against it', p_invoice_id; END IF;
  IF p_amount IS NULL OR p_amount <= 0 THEN RAISE EXCEPTION 'Payment amount must be positive'; END IF;
  ts := app_ts(p_received);
  IF p_received < (i.issued_at AT TIME ZONE 'Asia/Kolkata')::date THEN
    RAISE EXCEPTION 'Payment date % is before invoice % was issued (%). Record the payment on or after the issue date.',
      p_received, p_invoice_id, (i.issued_at AT TIME ZONE 'Asia/Kolkata')::date; END IF;
  ts := greatest(ts, i.issued_at);  -- same-day payment: never timestamp it before the invoice
  SELECT coalesce(sum(amount_inr),0) INTO paid FROM payments WHERE invoice_id = p_invoice_id;
  IF paid + p_amount > i.amount_inr THEN RAISE EXCEPTION 'Payment exceeds outstanding amount (%)', i.amount_inr - paid; END IF;
  INSERT INTO payments(invoice_id, amount_inr, received_at, source) VALUES (p_invoice_id, p_amount, ts, p_source) RETURNING * INTO pm;
  IF paid + p_amount = i.amount_inr THEN UPDATE invoices SET status = 'paid' WHERE invoice_id = p_invoice_id; END IF;
  SELECT event_starts_at INTO fest FROM event LIMIT 1;
  IF ts >= fest THEN notes := notes || 'Received after the festival opened: counts toward total cash, not the pre-festival objective.'::text; END IF;
  SELECT stage INTO stage_now FROM opps_asof(p_received) WHERE opportunity_id = i.opportunity_id;
  IF stage_now IS DISTINCT FROM 'partner_confirmed' THEN
    notes := notes || format('The partnership is %s on this date: the receipt is kept and flagged as refund or dispute risk.', coalesce(stage_now,'unknown')); END IF;
  PERFORM app_log(p_actor, 'record_payment', 'invoice', p_invoice_id::text, to_jsonb(pm));
  RETURN to_jsonb(pm) || jsonb_build_object('warning', CASE WHEN cardinality(notes) > 0 THEN array_to_string(notes, ' ') END);
END $$;

CREATE OR REPLACE FUNCTION app_void_invoice(p_invoice_id bigint, p_reason text DEFAULT NULL, p_actor text DEFAULT 'user')
RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE i invoices;
BEGIN
  SELECT * INTO i FROM invoices WHERE invoice_id = p_invoice_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Invoice % not found', p_invoice_id; END IF;
  IF EXISTS (SELECT 1 FROM payments WHERE invoice_id = p_invoice_id) THEN
    RAISE EXCEPTION 'Invoice % has payments recorded; it cannot be voided (receipts are kept for refunds or disputes)', p_invoice_id; END IF;
  UPDATE invoices SET status = 'void', terms = trim(coalesce(terms,'') || ' [void: ' || coalesce(p_reason,'no reason given') || ']')
  WHERE invoice_id = p_invoice_id RETURNING * INTO i;
  PERFORM app_log(p_actor, 'void_invoice', 'invoice', p_invoice_id::text, jsonb_build_object('reason', p_reason));
  RETURN to_jsonb(i);
END $$;

-- ---------------------------------------------------------------- campaigns, budget, team
CREATE OR REPLACE FUNCTION app_create_campaign(
  p_name text, p_channel text, p_owner_id text, p_start date, p_end date,
  p_objective text DEFAULT NULL, p_audience text DEFAULT NULL, p_budget_inr bigint DEFAULT 0,
  p_status text DEFAULT 'experiment', p_actor text DEFAULT 'user'
) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE cid text := app_new_id('SC');
BEGIN
  IF coalesce(trim(p_name),'') = '' THEN RAISE EXCEPTION 'Campaign name is required'; END IF;
  IF p_channel NOT IN ('email','linkedin','introduction','web_inbound') THEN
    RAISE EXCEPTION 'Channel must be email, linkedin, introduction or web_inbound'; END IF;
  IF p_end < p_start THEN RAISE EXCEPTION 'End date is before start date'; END IF;
  INSERT INTO sponsor_campaigns(sponsor_campaign_id, campaign_name, channel, objective, audience, owner_id,
                                planned_start_at, planned_end_at, created_at, source)
  VALUES (cid, p_name, p_channel, p_objective, p_audience, p_owner_id,
          (p_start::timestamp AT TIME ZONE 'Asia/Kolkata'), cf_eod(p_end), app_ts(p_start), 'app');
  INSERT INTO campaign_plan(sponsor_campaign_id, status, budget_inr, updated_by) VALUES (cid, p_status, coalesce(p_budget_inr,0), p_actor);
  PERFORM app_log(p_actor, 'create_campaign', 'campaign', cid, jsonb_build_object('name', p_name, 'channel', p_channel, 'budget', p_budget_inr));
  RETURN jsonb_build_object('sponsor_campaign_id', cid, 'campaign_name', p_name);
END $$;

CREATE OR REPLACE FUNCTION app_upsert_budget_line(
  p_line_id bigint DEFAULT NULL, p_category text DEFAULT NULL, p_strategy_id text DEFAULT NULL,
  p_planned_inr bigint DEFAULT NULL, p_committed_inr bigint DEFAULT NULL, p_spent_inr bigint DEFAULT NULL,
  p_note text DEFAULT NULL, p_actor text DEFAULT 'user'
) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE b budget_lines; approved numeric; planned numeric; used numeric; w text[] := ARRAY[]::text[];
BEGIN
  IF p_line_id IS NULL THEN
    IF coalesce(trim(p_category),'') = '' THEN RAISE EXCEPTION 'Category is required'; END IF;
    INSERT INTO budget_lines(category, strategy_id, planned_inr, committed_inr, spent_inr, note, source)
    VALUES (p_category, nullif(p_strategy_id,''), coalesce(p_planned_inr,0), coalesce(p_committed_inr,0), coalesce(p_spent_inr,0), p_note, 'app')
    RETURNING * INTO b;
  ELSE
    UPDATE budget_lines SET category = coalesce(p_category, category),
      strategy_id = CASE WHEN p_strategy_id IS NULL THEN strategy_id ELSE nullif(p_strategy_id,'') END,
      planned_inr = coalesce(p_planned_inr, planned_inr), committed_inr = coalesce(p_committed_inr, committed_inr),
      spent_inr = coalesce(p_spent_inr, spent_inr), note = coalesce(p_note, note)
    WHERE line_id = p_line_id RETURNING * INTO b;
    IF NOT FOUND THEN RAISE EXCEPTION 'Budget line % not found', p_line_id; END IF;
  END IF;
  SELECT value INTO approved FROM app_config WHERE key = 'acquisition_budget_inr';
  SELECT sum(planned_inr), sum(committed_inr + spent_inr) INTO planned, used FROM budget_lines;
  IF planned > approved THEN w := w || format('Planned allocations (₹%s) exceed the approved budget (₹%s).', planned, approved); END IF;
  IF used > approved THEN w := w || format('Committed plus spent (₹%s) exceeds the approved budget (₹%s).', used, approved); END IF;
  IF b.committed_inr + b.spent_inr > b.planned_inr THEN w := w || format('This line has used more than its plan (₹%s of ₹%s).', b.committed_inr + b.spent_inr, b.planned_inr); END IF;
  PERFORM app_log(p_actor, 'upsert_budget_line', 'budget_line', b.line_id::text, to_jsonb(b));
  RETURN to_jsonb(b) || jsonb_build_object('warning', CASE WHEN cardinality(w) > 0 THEN array_to_string(w, ' ') END);
END $$;

CREATE OR REPLACE FUNCTION app_set_team_member(
  p_owner_id text DEFAULT NULL, p_owner_name text DEFAULT NULL, p_role text DEFAULT NULL,
  p_hours_per_week numeric DEFAULT NULL, p_actor text DEFAULT 'user'
) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE t team;
BEGIN
  IF p_owner_id IS NULL THEN
    IF coalesce(trim(p_owner_name),'') = '' THEN RAISE EXCEPTION 'Name is required'; END IF;
    INSERT INTO team(owner_id, owner_name, role, hours_per_week, source)
    VALUES (app_new_id('T'), p_owner_name, p_role, coalesce(p_hours_per_week,0), 'app') RETURNING * INTO t;
  ELSE
    UPDATE team SET owner_name = coalesce(p_owner_name, owner_name), role = coalesce(p_role, role),
      hours_per_week = coalesce(p_hours_per_week, hours_per_week)
    WHERE owner_id = p_owner_id RETURNING * INTO t;
    IF NOT FOUND THEN RAISE EXCEPTION 'Team member % not found', p_owner_id; END IF;
  END IF;
  PERFORM app_log(p_actor, 'set_team_member', 'team', t.owner_id, to_jsonb(t));
  RETURN to_jsonb(t);
END $$;

CREATE OR REPLACE FUNCTION app_set_allocation(p_owner_id text, p_strategy_id text, p_hours_per_week numeric, p_actor text DEFAULT 'user')
RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE avail numeric; alloc numeric;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM team WHERE owner_id = p_owner_id) THEN RAISE EXCEPTION 'Team member % not found', p_owner_id; END IF;
  IF NOT EXISTS (SELECT 1 FROM strategies WHERE strategy_id = p_strategy_id) THEN RAISE EXCEPTION 'Strategy % not found', p_strategy_id; END IF;
  IF coalesce(p_hours_per_week,0) <= 0 THEN
    DELETE FROM team_allocations WHERE owner_id = p_owner_id AND strategy_id = p_strategy_id;
  ELSE
    INSERT INTO team_allocations VALUES (p_owner_id, p_strategy_id, p_hours_per_week)
    ON CONFLICT (owner_id, strategy_id) DO UPDATE SET hours_per_week = EXCLUDED.hours_per_week;
  END IF;
  SELECT hours_per_week INTO avail FROM team WHERE owner_id = p_owner_id;
  SELECT coalesce(sum(hours_per_week),0) INTO alloc FROM team_allocations WHERE owner_id = p_owner_id;
  PERFORM app_log(p_actor, 'set_allocation', 'team', p_owner_id, jsonb_build_object('strategy', p_strategy_id, 'hours', p_hours_per_week));
  RETURN jsonb_build_object('owner_id', p_owner_id, 'allocated', alloc, 'available', avail,
    'warning', CASE WHEN alloc > avail THEN format('Allocated %s h/week exceeds the %s h/week this person has available.', alloc, avail) END);
END $$;

-- Planning defaults (assumptions, not source data). Called by the seed and by reset.
CREATE OR REPLACE FUNCTION seed_plan_defaults() RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  -- Example tasks (labelled as examples) so the task list shows how work is tracked on first visit. Reset restores them.
  IF NOT EXISTS (SELECT 1 FROM tasks WHERE origin = 'example') THEN
    INSERT INTO tasks(title, description, owner_id, due_date, priority, status, related_type, related_id, origin, evidence) VALUES
      ('Open a deal with Pebble Learning', 'Warm brand from Creator Network Referrals, qualified on 23 Jan and still without a deal. Book a meeting and send the proposal.',
       'T05', '2025-03-17', 'high', 'todo', 'brand', 'A161', 'example', 'Every won warm brand in 2025 got a deal within 4 days of qualifying.'),
      ('Invoice Beardo for the confirmed partnership', 'Confirmed cash deal with no invoice. Invoice in full with a promised pay date.',
       'T02', '2025-03-15', 'high', 'in_progress', 'opportunity', 'O001', 'example', 'Confirmed value only becomes cash before the festival once it is invoiced and paid.'),
      ('Agree a close date with Evergreen Pantry', 'In negotiation. Confirm the package and a signing date before the deadline 10 days out.',
       'T01', '2025-03-20', 'medium', 'todo', 'opportunity', 'O048', 'example', 'Deals sign about 10 days after the proposal on average.'),
      ('Ask three past sponsors for introductions', 'S3 referral engine: ask Beardo, Aster Living and one partner for two introductions each.',
       'T03', '2025-03-21', 'medium', 'todo', 'strategy', 'S3', 'example', '88% of 2025 introductions reached a meeting.');
  END IF;
  -- Planned festival's 34 packages (list value Rs 30.5L). Premium prices are an optional, untested experiment.
  INSERT INTO packages(tier_id, label, capacity, price_inr, premium_price_inr, sort_order) VALUES
    ('title','Title',1,200000,250000,1), ('associate','Associate',1,150000,175000,2),
    ('major','Major partnership',6,125000,NULL,3), ('flagship','Flagship event',8,100000,NULL,4),
    ('event','Regular event',10,75000,NULL,5), ('stall','Activation stall',8,50000,NULL,6)
  ON CONFLICT (tier_id) DO UPDATE SET label=EXCLUDED.label, capacity=EXCLUDED.capacity, price_inr=EXCLUDED.price_inr,
    premium_price_inr=EXCLUDED.premium_price_inr, sort_order=EXCLUDED.sort_order;
  DELETE FROM team_allocations; DELETE FROM budget_lines; DELETE FROM strategies;
  INSERT INTO strategies VALUES
    ('S1', 'Qualified-to-proposal conversion', 'Open a deal within 4 days of qualification; recover qualified brands left without one', 1),
    ('S2', 'Cash-first contracting and collection', 'Invoice on confirmation, chase payment, test advance terms', 2),
    ('S3', 'Warm referral expansion', 'Alumni, creator and existing-partner introductions; capped commission pilot', 3),
    ('S4', 'Inbound sponsorship engine', 'Sponsorship portal, transparent packages, rapid response', 4),
    ('S5', 'Value-based packaging and negotiation', 'Packages matched to sponsor goals; premium tier test; no mid-negotiation price raises', 5),
    ('X1', 'Cold outreach pilot (capped)', 'Max 10% of effort, 20 targeted brands, stop rules', 6);
  INSERT INTO budget_lines(category, strategy_id, planned_inr, note) VALUES
    ('Referral commission reserve', 'S3', 25000, '5% of attributable cash received before the festival; external partners only; pilot'),
    ('Alumni and partner networking', 'S3', 20000, NULL),
    ('Sponsor meetings and travel', 'S1', 20000, NULL),
    ('Inbound portal and sales collateral', 'S4', 15000, NULL),
    ('Prospect research and outreach tools', 'X1', 10000, NULL),
    ('Experimentation and contingency', NULL, 10000, NULL);
  UPDATE team SET hours_per_week = 10 WHERE source = 'historical';
  -- Plan: a sponsorship team of 6 (the 4 owners in the 2025 data plus 2 planned recruits), 10 h/week each = 60 h/week.
  -- Sized from the forecast's weekly workload: base fits at 4 h per worked deal; stretch needs peak-week help.
  INSERT INTO team(owner_id, owner_name, role, hours_per_week, source) VALUES
    ('P01', 'Planned recruit 1', 'Sponsorship associate (planned)', 10, 'plan'),
    ('P02', 'Planned recruit 2', 'Sponsorship associate (planned)', 10, 'plan')
  ON CONFLICT (owner_id) DO UPDATE SET owner_name = EXCLUDED.owner_name, role = EXCLUDED.role,
    hours_per_week = EXCLUDED.hours_per_week, source = EXCLUDED.source;
  INSERT INTO team_allocations(owner_id, strategy_id, hours_per_week)
  SELECT v.owner_id, v.strategy_id, v.h FROM (VALUES
    ('T01','S3',5),('T01','S1',3),('T01','S2',2),
    ('T02','S4',5),('T02','X1',3),('T02','S1',2),
    ('T03','S1',5),('T03','S5',3),('T03','S2',2),
    ('T05','S3',5),('T05','S1',3),('T05','S2',2),
    ('P01','S1',4),('P01','S2',3),('P01','S3',3),
    ('P02','S3',4),('P02','S4',3),('P02','S1',3)) v(owner_id, strategy_id, h)
  WHERE v.owner_id IN (SELECT owner_id FROM team);
END $$;

-- ---------------------------------------------------------------- reset (for graders / demos)
CREATE OR REPLACE FUNCTION app_reset_to_source() RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE n jsonb;
BEGIN
  n := jsonb_build_object(
    'opportunity_versions', (SELECT count(*) FROM opportunity_history WHERE source <> 'historical'),
    'opportunities', (SELECT count(*) FROM opportunities WHERE source <> 'historical'),
    'qualification_versions', (SELECT count(*) FROM qualification_history WHERE source <> 'historical'),
    'campaigns', (SELECT count(*) FROM sponsor_campaigns WHERE source <> 'historical'),
    'team_members', (SELECT count(*) FROM team WHERE source <> 'historical'),
    'tasks', (SELECT count(*) FROM tasks), 'invoices', (SELECT count(*) FROM invoices), 'payments', (SELECT count(*) FROM payments),
    'deal_tiers_set', (SELECT count(*) FROM opportunities WHERE proposed_tier IS NOT NULL),
    'saved_plan_settings', (SELECT count(*) FROM plan_settings));
  DELETE FROM payments; DELETE FROM invoices; DELETE FROM tasks; DELETE FROM plan_settings;
  UPDATE opportunities SET proposed_tier = NULL WHERE proposed_tier IS NOT NULL;
  DELETE FROM opportunity_history WHERE source <> 'historical';
  DELETE FROM opportunities WHERE source <> 'historical';
  DELETE FROM qualification_history WHERE source <> 'historical';
  DELETE FROM campaign_plan WHERE sponsor_campaign_id IN (SELECT sponsor_campaign_id FROM sponsor_campaigns WHERE source <> 'historical');
  DELETE FROM sponsor_campaigns WHERE source <> 'historical';
  UPDATE campaign_plan SET status='active', decision=NULL, decision_rationale=NULL, budget_inr=0, updated_at=now(), updated_by='reset';
  DELETE FROM team_allocations WHERE owner_id IN (SELECT owner_id FROM team WHERE source <> 'historical');
  DELETE FROM team WHERE source <> 'historical';
  PERFORM seed_plan_defaults();
  INSERT INTO activity_log(actor, action, detail) VALUES ('system', 'reset_to_source', n);
  RETURN n;
END $$;

-- ---------------------------------------------------------------- Supabase hardening
-- The app talks to Postgres server-side only. Enable RLS with no policies so the public
-- REST API (anon/authenticated roles) cannot read or write; the server role bypasses RLS.
DO $$ DECLARE t text; BEGIN
  FOR t IN SELECT tablename FROM pg_tables WHERE schemaname = 'public' LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
  END LOOP;
END $$;

-- ===================== db/004_seed.sql
-- Generated by scripts/build_seed.py from the supplied source pack. Do not edit by hand.
BEGIN;
INSERT INTO event(event_name,history_start,history_end,event_starts_at,event_ends_at,timezone,currency,fictional) VALUES ('CampusFest 2025','2025-01-15T00:00:00+05:30','2025-04-20T00:00:00+05:30','2025-04-12T10:00:00+05:30','2025-04-13T20:00:00+05:30','Asia/Kolkata','INR',TRUE);
INSERT INTO team(owner_id,owner_name) VALUES ('T01','Riya Kapoor');
INSERT INTO team(owner_id,owner_name) VALUES ('T02','Kabir Shah');
INSERT INTO team(owner_id,owner_name) VALUES ('T03','Meera Iyer');
INSERT INTO team(owner_id,owner_name) VALUES ('T05','Nisha Rao');
INSERT INTO targets(effective_at,target_version,qualified_brands_goal,confirmed_partnerships_goal) VALUES ('2025-01-15T09:00:00+05:30','Sponsor launch plan',40,20);
INSERT INTO targets(effective_at,target_version,qualified_brands_goal,confirmed_partnerships_goal) VALUES ('2025-03-15T09:00:00+05:30','Sponsor revised plan',55,28);
INSERT INTO sponsor_campaigns(sponsor_campaign_id,campaign_name,channel,objective,audience,owner_id,planned_start_at,planned_end_at,created_at) VALUES ('SC01','Brand Discovery Email','email','Start conversations with relevant consumer brands','Uncontacted consumer-brand marketing teams','T02','2025-01-20T09:00:00+05:30','2025-04-10T18:00:00+05:30','2025-01-15T08:00:00+05:30');
INSERT INTO sponsor_campaigns(sponsor_campaign_id,campaign_name,channel,objective,audience,owner_id,planned_start_at,planned_end_at,created_at) VALUES ('SC02','Warm Partner Introductions','introduction','Convert trusted introductions into qualified sponsor conversations','Brands introduced by alumni and existing partners','T01','2025-01-20T09:00:00+05:30','2025-04-10T18:00:00+05:30','2025-01-15T08:00:00+05:30');
INSERT INTO sponsor_campaigns(sponsor_campaign_id,campaign_name,channel,objective,audience,owner_id,planned_start_at,planned_end_at,created_at) VALUES ('SC03','Brand Leader LinkedIn','linkedin','Reach partnership decision makers and validate interest','Marketing and partnerships leaders','T01','2025-01-20T09:00:00+05:30','2025-04-10T18:00:00+05:30','2025-01-15T08:00:00+05:30');
INSERT INTO sponsor_campaigns(sponsor_campaign_id,campaign_name,channel,objective,audience,owner_id,planned_start_at,planned_end_at,created_at) VALUES ('SC04','Partner Interest Form','web_inbound','Qualify inbound sponsorship requests','Brands submitting the festival partner form','T02','2025-01-20T09:00:00+05:30','2025-04-10T18:00:00+05:30','2025-01-15T08:00:00+05:30');
INSERT INTO sponsor_campaigns(sponsor_campaign_id,campaign_name,channel,objective,audience,owner_id,planned_start_at,planned_end_at,created_at) VALUES ('SC05','Creator Network Referrals','introduction','Find relevant brands through creator relationships','Brands referred by creators and community partners','T05','2025-01-20T09:00:00+05:30','2025-04-10T18:00:00+05:30','2025-01-15T08:00:00+05:30');
INSERT INTO sponsor_campaigns(sponsor_campaign_id,campaign_name,channel,objective,audience,owner_id,planned_start_at,planned_end_at,created_at) VALUES ('SC06','Past Conversation Revival','email','Restart dormant sponsor conversations','Previously researched brands without a current response','T02','2025-01-20T09:00:00+05:30','2025-04-10T18:00:00+05:30','2025-01-15T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A017','Bramble Pantry','Consumer products','T02','2025-02-27T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A094','Indigo Wellness','Mobility','T02','2025-03-14T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A166','Pebble Works','Education','T05','2025-02-21T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A136','Meadow Works','Education','T01','2025-03-08T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A031','Cedar Learning','Education','T02','2025-02-23T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A073','Glow Collective','Media','T02','2025-03-17T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A120','Lumen Active','Food and beverage','T02','2025-01-30T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A093','Indigo Collective','Media','T02','2025-03-07T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A155','Olive Threads','Food and beverage','T02','2025-02-19T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A088','Indigo Studio','Media','T02','2025-01-31T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A060','Fable Active','Food and beverage','T02','2025-03-01T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A138','Nimble Studio','Media','T01','2025-03-22T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A079','Hearth Devices','Mobility','T02','2025-02-12T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A002','Juniper Foods','Food and beverage','T05','2025-01-15T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A144','Nimble Wellness','Mobility','T01','2025-02-17T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A051','Evergreen Learning','Education','T01','2025-03-13T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A071','Glow Learning','Education','T02','2025-03-03T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A033','Cedar Collective','Media','T01','2025-01-21T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A105','Juniper Threads','Food and beverage','T02','2025-03-16T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A021','Bramble Learning','Education','T01','2025-03-11T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A067','Glow Pantry','Consumer products','T02','2025-02-03T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A054','Evergreen Wellness','Mobility','T01','2025-01-18T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A046','Daybreak Works','Education','T02','2025-02-06T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A074','Glow Wellness','Mobility','T02','2025-03-24T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A025','Bramble Threads','Food and beverage','T05','2025-02-09T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A180','Willow Active','Food and beverage','T02','2025-03-16T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A137','Nimble Pantry','Consumer products','T01','2025-03-15T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A122','Lumen Living','Consumer products','T02','2025-02-13T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A008','Aster Studio','Media','T02','2025-01-31T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A030','Cedar Active','Food and beverage','T01','2025-02-16T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A126','Lumen Works','Education','T02','2025-03-13T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A009','Aster Devices','Mobility','T01','2025-02-03T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A016','Aster Works','Education','T05','2025-02-21T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A143','Nimble Collective','Media','T01','2025-02-10T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A175','Ripple Threads','Food and beverage','T02','2025-02-09T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A169','Ripple Devices','Mobility','T05','2025-03-14T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A082','Hearth Living','Consumer products','T02','2025-03-05T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A114','Kindred Wellness','Mobility','T02','2025-03-04T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A011','Aster Learning','Education','T02','2025-01-17T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A125','Lumen Threads','Food and beverage','T02','2025-03-06T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A161','Pebble Learning','Education','T05','2025-01-17T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A039','Daybreak Devices','Mobility','T01','2025-02-18T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A036','Cedar Works','Education','T01','2025-01-28T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A149','Olive Devices','Mobility','T01','2025-03-24T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A085','Hearth Threads','Food and beverage','T02','2025-03-26T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A139','Nimble Devices','Mobility','T01','2025-03-29T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A160','Pebble Active','Food and beverage','T02','2025-03-26T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A121','Lumen Learning','Education','T02','2025-02-06T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A111','Kindred Learning','Education','T02','2025-02-11T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A077','Hearth Pantry','Consumer products','T02','2025-01-29T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A047','Evergreen Pantry','Consumer products','T02','2025-02-13T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A018','Bramble Studio','Media','T01','2025-03-02T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A098','Juniper Studio','Media','T02','2025-01-26T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A042','Daybreak Living','Consumer products','T01','2025-03-11T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A089','Indigo Devices','Mobility','T02','2025-02-07T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A057','Fable Pantry','Consumer products','T01','2025-02-08T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A027','Cedar Pantry','Consumer products','T01','2025-02-23T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A090','Indigo Active','Food and beverage','T02','2025-02-14T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A015','Aster Threads','Food and beverage','T01','2025-02-14T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A078','Hearth Studio','Media','T02','2025-02-05T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A083','Hearth Collective','Media','T02','2025-03-12T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A131','Meadow Learning','Education','T02','2025-02-01T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A040','Daybreak Active','Food and beverage','T02','2025-02-25T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A168','Ripple Studio','Media','T05','2025-03-07T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A001','Beardo','Personal care','T01','2025-03-03T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A048','Evergreen Studio','Media','T01','2025-02-20T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A003','Mosaic Mobility','Mobility','T02','2025-01-15T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A110','Kindred Active','Food and beverage','T02','2025-02-04T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A101','Juniper Learning','Education','T02','2025-02-16T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A081','Hearth Learning','Education','T02','2025-02-26T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A038','Daybreak Studio','Media','T02','2025-02-11T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A119','Lumen Devices','Mobility','T02','2025-01-23T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A146','Nimble Works','Education','T01','2025-03-03T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A075','Glow Threads','Food and beverage','T02','2025-01-15T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A069','Glow Devices','Mobility','T02','2025-02-17T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A106','Juniper Works','Education','T02','2025-03-23T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A170','Ripple Active','Food and beverage','T05','2025-03-21T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A014','Aster Wellness','Mobility','T02','2025-02-07T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A055','Evergreen Threads','Food and beverage','T02','2025-01-25T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A056','Evergreen Works','Education','T02','2025-02-01T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A044','Daybreak Wellness','Mobility','T02','2025-01-23T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A034','Cedar Wellness','Mobility','T02','2025-01-19T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A134','Meadow Wellness','Mobility','T02','2025-02-22T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A026','Bramble Works','Education','T02','2025-02-16T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A028','Cedar Studio','Media','T02','2025-02-02T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A142','Nimble Living','Consumer products','T01','2025-02-03T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A124','Lumen Wellness','Mobility','T02','2025-02-27T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A097','Juniper Pantry','Consumer products','T02','2025-01-19T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A004','Harbor Beverages','Food and beverage','T01','2025-01-15T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A102','Juniper Living','Consumer products','T02','2025-02-23T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A177','Willow Pantry','Consumer products','T02','2025-02-23T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A148','Olive Studio','Media','T01','2025-03-17T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A165','Pebble Threads','Food and beverage','T05','2025-02-14T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A064','Fable Wellness','Mobility','T02','2025-03-29T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A084','Hearth Wellness','Mobility','T02','2025-03-19T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A152','Olive Living','Consumer products','T02','2025-01-29T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A019','Bramble Devices','Mobility','T05','2025-03-05T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A045','Daybreak Threads','Food and beverage','T01','2025-01-30T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A109','Kindred Devices','Mobility','T02','2025-01-28T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A162','Pebble Living','Consumer products','T05','2025-01-24T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A087','Indigo Pantry','Consumer products','T02','2025-01-24T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A020','Bramble Active','Food and beverage','T02','2025-03-08T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A117','Lumen Pantry','Consumer products','T02','2025-03-25T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A013','Aster Collective','Media','T05','2025-01-31T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A024','Bramble Wellness','Mobility','T01','2025-02-02T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A100','Juniper Active','Food and beverage','T02','2025-02-09T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A163','Pebble Collective','Media','T05','2025-01-31T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A132','Meadow Living','Consumer products','T02','2025-02-08T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A086','Hearth Works','Education','T02','2025-01-17T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A065','Fable Threads','Food and beverage','T02','2025-01-20T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A053','Evergreen Collective','Media','T02','2025-01-25T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A140','Nimble Active','Food and beverage','T01','2025-01-20T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A061','Fable Learning','Education','T02','2025-03-08T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A178','Willow Studio','Media','T02','2025-03-02T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A176','Ripple Works','Education','T02','2025-02-16T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A151','Olive Learning','Education','T02','2025-01-22T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A005','Cobalt Learning','Education','T01','2025-01-15T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A076','Glow Works','Education','T02','2025-01-22T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A062','Fable Living','Consumer products','T02','2025-03-15T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A104','Juniper Wellness','Mobility','T02','2025-03-09T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A172','Ripple Living','Consumer products','T02','2025-01-19T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A147','Olive Pantry','Consumer products','T01','2025-03-10T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A043','Daybreak Collective','Media','T02','2025-01-16T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A159','Pebble Devices','Mobility','T02','2025-03-19T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A171','Ripple Learning','Education','T02','2025-03-28T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A173','Ripple Collective','Media','T02','2025-01-26T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A129','Meadow Devices','Mobility','T02','2025-01-18T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A070','Glow Active','Food and beverage','T02','2025-02-24T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A107','Kindred Pantry','Consumer products','T02','2025-03-30T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A112','Kindred Living','Consumer products','T02','2025-02-18T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A049','Evergreen Devices','Mobility','T02','2025-02-27T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A164','Pebble Wellness','Mobility','T05','2025-02-07T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A066','Fable Works','Education','T02','2025-01-27T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A006','Maple Devices','Consumer products','T05','2025-01-15T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A118','Lumen Studio','Media','T02','2025-01-16T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A150','Olive Active','Food and beverage','T01','2025-01-15T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A133','Meadow Collective','Media','T02','2025-02-15T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A141','Nimble Learning','Education','T01','2025-01-27T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A103','Juniper Collective','Media','T02','2025-03-02T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A096','Indigo Works','Education','T02','2025-03-28T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A174','Ripple Wellness','Mobility','T02','2025-02-02T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A029','Cedar Devices','Mobility','T02','2025-02-09T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A059','Fable Devices','Mobility','T02','2025-02-22T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A153','Olive Collective','Media','T02','2025-02-05T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A050','Evergreen Active','Food and beverage','T02','2025-03-06T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A063','Fable Collective','Media','T02','2025-03-22T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A158','Pebble Studio','Media','T02','2025-03-12T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A058','Fable Studio','Media','T02','2025-02-15T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A032','Cedar Living','Consumer products','T02','2025-03-02T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A127','Meadow Pantry','Consumer products','T02','2025-03-20T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A095','Indigo Threads','Food and beverage','T02','2025-03-21T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A052','Evergreen Living','Consumer products','T02','2025-01-19T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A091','Indigo Learning','Education','T02','2025-02-21T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A115','Kindred Threads','Food and beverage','T02','2025-03-11T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A130','Meadow Active','Food and beverage','T02','2025-01-25T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A157','Pebble Pantry','Consumer products','T02','2025-03-05T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A128','Meadow Studio','Media','T02','2025-03-27T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A010','Aster Active','Food and beverage','T05','2025-02-06T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A080','Hearth Active','Food and beverage','T02','2025-02-19T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A023','Bramble Collective','Media','T02','2025-01-26T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A123','Lumen Collective','Media','T02','2025-02-20T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A041','Daybreak Learning','Education','T02','2025-03-04T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A012','Aster Living','Consumer products','T01','2025-01-24T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A022','Bramble Living','Consumer products','T05','2025-01-19T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A156','Olive Works','Education','T02','2025-02-26T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A113','Kindred Collective','Media','T02','2025-02-25T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A108','Kindred Studio','Media','T02','2025-01-21T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A035','Cedar Threads','Food and beverage','T02','2025-01-21T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A116','Kindred Works','Education','T02','2025-03-18T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A092','Indigo Living','Consumer products','T02','2025-02-28T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A099','Juniper Devices','Mobility','T02','2025-02-02T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A135','Meadow Threads','Food and beverage','T02','2025-03-01T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A072','Glow Living','Consumer products','T02','2025-03-10T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A007','Aster Pantry','Consumer products','T05','2025-01-28T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A068','Glow Studio','Media','T02','2025-02-10T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A145','Nimble Threads','Food and beverage','T01','2025-02-24T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A179','Willow Devices','Mobility','T02','2025-03-09T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A154','Olive Wellness','Mobility','T02','2025-02-12T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A037','Daybreak Pantry','Consumer products','T02','2025-02-04T08:00:00+05:30');
INSERT INTO brands(brand_id,brand_name,industry,owner_id,created_at) VALUES ('A167','Ripple Pantry','Consumer products','T05','2025-02-28T08:00:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON080','Kiran Jain','Brand Marketing Lead','A040','2025-02-25T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON049','Rohan Gupta','Partnerships Manager','A025','2025-02-09T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON179','Yash Patel','Partnerships Manager','A090','2025-02-14T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON116','Kiran Malhotra','Brand Marketing Lead','A058','2025-02-15T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON077','Diya Jain','Partnerships Manager','A039','2025-02-18T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON190','Neel Rao','Partnerships Manager','A100','2025-02-09T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON001','Aanya Bhat','Partnerships Manager','A001','2025-03-03T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON086','Sana Jain','Brand Marketing Lead','A043','2025-01-16T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON257','Diya Verma','Partnerships Manager','A167','2025-02-28T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON182','Aarav Rao','Partnerships Manager','A092','2025-02-28T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON151','Kavya Nair','Partnerships Manager','A076','2025-01-22T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON236','Aarav Sinha','Partnerships Manager','A146','2025-03-03T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON081','Meera Jain','Partnerships Manager','A041','2025-03-04T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON188','Kiran Rao','Partnerships Manager','A098','2025-01-26T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON022','Dev Das','Brand Marketing Lead','A011','2025-01-17T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON220','Dev Shah','Partnerships Manager','A130','2025-01-25T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON108','Zoya Kapoor','Brand Marketing Lead','A054','2025-01-18T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON268','Vikram Verma','Partnerships Manager','A178','2025-03-02T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON025','Kavya Das','Partnerships Manager','A013','2025-01-31T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON255','Anika Verma','Partnerships Manager','A165','2025-02-14T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON146','Aarav Nair','Brand Marketing Lead','A073','2025-03-17T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON131','Diya Menon','Partnerships Manager','A066','2025-01-27T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON143','Yash Menon','Partnerships Manager','A072','2025-03-10T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON137','Nisha Menon','Partnerships Manager','A069','2025-02-17T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON242','Kiran Sinha','Partnerships Manager','A152','2025-01-29T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON109','Aanya Malhotra','Partnerships Manager','A055','2025-01-25T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON207','Meera Sen','Partnerships Manager','A117','2025-03-25T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON214','Vikram Sen','Partnerships Manager','A124','2025-02-27T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON150','Ishaan Nair','Brand Marketing Lead','A075','2025-01-15T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON222','Ishaan Shah','Partnerships Manager','A132','2025-02-08T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON082','Neel Jain','Brand Marketing Lead','A041','2025-03-04T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON169','Kavya Patel','Partnerships Manager','A085','2025-03-26T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON156','Priya Nair','Brand Marketing Lead','A078','2025-02-05T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON068','Sana Iyer','Brand Marketing Lead','A034','2025-01-19T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON035','Yash Das','Partnerships Manager','A018','2025-03-02T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON203','Diya Sen','Partnerships Manager','A113','2025-02-25T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON113','Diya Malhotra','Partnerships Manager','A057','2025-02-08T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON172','Neel Patel','Brand Marketing Lead','A086','2025-01-17T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON154','Neel Nair','Brand Marketing Lead','A077','2025-01-29T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON192','Priya Rao','Partnerships Manager','A102','2025-02-23T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON119','Nisha Malhotra','Partnerships Manager','A060','2025-03-01T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON105','Tara Kapoor','Partnerships Manager','A053','2025-01-25T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON095','Diya Kapoor','Partnerships Manager','A048','2025-02-20T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON076','Dev Jain','Brand Marketing Lead','A038','2025-02-11T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON092','Aarav Kapoor','Brand Marketing Lead','A046','2025-02-06T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON195','Tara Rao','Partnerships Manager','A105','2025-03-16T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON100','Neel Kapoor','Brand Marketing Lead','A050','2025-03-06T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON254','Aarav Verma','Partnerships Manager','A164','2025-02-07T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON048','Priya Gupta','Brand Marketing Lead','A024','2025-02-02T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON206','Kiran Sen','Partnerships Manager','A116','2025-03-18T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON098','Kiran Kapoor','Brand Marketing Lead','A049','2025-02-27T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON129','Anika Menon','Partnerships Manager','A065','2025-01-20T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON194','Sana Rao','Partnerships Manager','A104','2025-03-09T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON084','Priya Jain','Brand Marketing Lead','A042','2025-03-11T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON252','Zoya Sinha','Partnerships Manager','A162','2025-01-24T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON061','Kavya Iyer','Partnerships Manager','A031','2025-02-23T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON054','Zoya Gupta','Brand Marketing Lead','A027','2025-02-23T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON140','Sana Menon','Brand Marketing Lead','A070','2025-02-24T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON078','Ishaan Jain','Brand Marketing Lead','A039','2025-02-18T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON167','Diya Patel','Partnerships Manager','A084','2025-03-19T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON229','Rohan Shah','Partnerships Manager','A139','2025-03-29T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON166','Dev Patel','Brand Marketing Lead','A083','2025-03-12T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON250','Vikram Sinha','Partnerships Manager','A160','2025-03-26T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON209','Nisha Sen','Partnerships Manager','A119','2025-01-23T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON201','Anika Sen','Partnerships Manager','A111','2025-02-11T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON070','Vikram Iyer','Brand Marketing Lead','A035','2025-01-21T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON097','Kavya Kapoor','Partnerships Manager','A049','2025-02-27T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON024','Ishaan Das','Brand Marketing Lead','A012','2025-01-24T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON149','Diya Nair','Partnerships Manager','A075','2025-01-15T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON219','Anika Shah','Partnerships Manager','A129','2025-01-18T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON157','Rohan Nair','Partnerships Manager','A079','2025-02-12T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON090','Zoya Jain','Brand Marketing Lead','A045','2025-01-30T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON012','Priya Bhat','Brand Marketing Lead','A006','2025-01-15T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON132','Ishaan Menon','Brand Marketing Lead','A066','2025-01-27T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON181','Aanya Rao','Partnerships Manager','A091','2025-02-21T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON106','Vikram Kapoor','Brand Marketing Lead','A053','2025-01-25T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON075','Anika Jain','Partnerships Manager','A038','2025-02-11T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON020','Aarav Das','Brand Marketing Lead','A010','2025-02-06T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON218','Aarav Shah','Partnerships Manager','A128','2025-03-27T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON185','Diya Rao','Partnerships Manager','A095','2025-03-21T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON017','Yash Bhat','Partnerships Manager','A009','2025-02-03T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON032','Sana Das','Brand Marketing Lead','A016','2025-02-21T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON008','Kiran Bhat','Brand Marketing Lead','A004','2025-01-15T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON270','Meera Rao','Partnerships Manager','A180','2025-03-16T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON073','Aanya Jain','Partnerships Manager','A037','2025-02-04T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON088','Vikram Jain','Brand Marketing Lead','A044','2025-01-23T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON217','Aanya Shah','Partnerships Manager','A127','2025-03-20T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON029','Nisha Das','Partnerships Manager','A015','2025-02-14T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON176','Sana Patel','Brand Marketing Lead','A088','2025-01-31T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON260','Kiran Verma','Partnerships Manager','A170','2025-03-21T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON021','Anika Das','Partnerships Manager','A011','2025-01-17T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON240','Ishaan Sinha','Partnerships Manager','A150','2025-01-15T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON120','Priya Malhotra','Brand Marketing Lead','A060','2025-03-01T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON158','Sana Nair','Brand Marketing Lead','A079','2025-02-12T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON223','Kavya Shah','Partnerships Manager','A133','2025-02-15T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON013','Rohan Bhat','Partnerships Manager','A007','2025-01-28T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON216','Zoya Sen','Partnerships Manager','A126','2025-03-13T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON212','Sana Sen','Partnerships Manager','A122','2025-02-13T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON193','Rohan Rao','Partnerships Manager','A103','2025-03-02T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON245','Nisha Sinha','Partnerships Manager','A155','2025-02-19T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON205','Kavya Sen','Partnerships Manager','A115','2025-03-11T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON096','Ishaan Kapoor','Brand Marketing Lead','A048','2025-02-20T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON037','Aanya Gupta','Partnerships Manager','A019','2025-03-05T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON114','Ishaan Malhotra','Brand Marketing Lead','A057','2025-02-08T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON267','Tara Verma','Partnerships Manager','A177','2025-02-23T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON071','Yash Iyer','Partnerships Manager','A036','2025-01-28T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON165','Anika Patel','Partnerships Manager','A083','2025-03-12T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON144','Zoya Menon','Brand Marketing Lead','A072','2025-03-10T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON162','Zoya Nair','Brand Marketing Lead','A081','2025-02-26T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON184','Dev Rao','Partnerships Manager','A094','2025-03-14T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON019','Aanya Das','Partnerships Manager','A010','2025-02-06T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON256','Dev Verma','Partnerships Manager','A166','2025-02-21T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON259','Kavya Verma','Partnerships Manager','A169','2025-03-14T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON067','Rohan Iyer','Partnerships Manager','A034','2025-01-19T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON147','Anika Nair','Partnerships Manager','A074','2025-03-24T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON248','Sana Sinha','Partnerships Manager','A158','2025-03-12T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON262','Neel Verma','Partnerships Manager','A172','2025-01-19T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON230','Sana Shah','Partnerships Manager','A140','2025-01-20T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON197','Yash Rao','Partnerships Manager','A107','2025-03-30T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON133','Kavya Menon','Partnerships Manager','A067','2025-02-03T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON210','Priya Sen','Partnerships Manager','A120','2025-01-30T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON234','Zoya Shah','Partnerships Manager','A144','2025-02-17T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON091','Aanya Kapoor','Partnerships Manager','A046','2025-02-06T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON200','Aarav Sen','Partnerships Manager','A110','2025-02-04T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON015','Tara Bhat','Partnerships Manager','A008','2025-01-31T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON191','Nisha Rao','Partnerships Manager','A101','2025-02-16T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON117','Meera Malhotra','Partnerships Manager','A059','2025-02-22T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON126','Zoya Malhotra','Brand Marketing Lead','A063','2025-03-22T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON183','Anika Rao','Partnerships Manager','A093','2025-03-07T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON055','Aanya Iyer','Partnerships Manager','A028','2025-02-02T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON198','Zoya Rao','Partnerships Manager','A108','2025-01-21T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON058','Dev Iyer','Brand Marketing Lead','A029','2025-02-09T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON213','Tara Sen','Partnerships Manager','A123','2025-02-20T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON235','Aanya Sinha','Partnerships Manager','A145','2025-02-24T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON107','Yash Kapoor','Partnerships Manager','A054','2025-01-18T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON066','Priya Iyer','Brand Marketing Lead','A033','2025-01-21T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON139','Rohan Menon','Partnerships Manager','A070','2025-02-24T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON051','Tara Gupta','Partnerships Manager','A026','2025-02-16T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON141','Tara Menon','Partnerships Manager','A071','2025-03-03T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON127','Aanya Menon','Partnerships Manager','A064','2025-03-29T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON177','Tara Patel','Partnerships Manager','A089','2025-02-07T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON251','Yash Sinha','Partnerships Manager','A161','2025-01-17T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON030','Priya Das','Brand Marketing Lead','A015','2025-02-14T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON125','Yash Malhotra','Partnerships Manager','A063','2025-03-22T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON062','Kiran Iyer','Brand Marketing Lead','A031','2025-02-23T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON244','Neel Sinha','Partnerships Manager','A154','2025-02-12T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON065','Nisha Iyer','Partnerships Manager','A033','2025-01-21T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON074','Aarav Jain','Brand Marketing Lead','A037','2025-02-04T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON163','Aanya Patel','Partnerships Manager','A082','2025-03-05T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON142','Vikram Menon','Brand Marketing Lead','A071','2025-03-03T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON110','Aarav Malhotra','Brand Marketing Lead','A055','2025-01-25T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON036','Zoya Das','Brand Marketing Lead','A018','2025-03-02T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON079','Kavya Jain','Partnerships Manager','A040','2025-02-25T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON115','Kavya Malhotra','Partnerships Manager','A058','2025-02-15T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON187','Kavya Rao','Partnerships Manager','A097','2025-01-19T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON101','Nisha Kapoor','Partnerships Manager','A051','2025-03-13T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON004','Dev Bhat','Brand Marketing Lead','A002','2025-01-15T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON178','Vikram Patel','Brand Marketing Lead','A089','2025-02-07T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON011','Nisha Bhat','Partnerships Manager','A006','2025-01-15T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON072','Zoya Iyer','Brand Marketing Lead','A036','2025-01-28T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON059','Diya Iyer','Partnerships Manager','A030','2025-02-16T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON123','Tara Malhotra','Partnerships Manager','A062','2025-03-15T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON045','Meera Gupta','Partnerships Manager','A023','2025-01-26T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON238','Dev Sinha','Partnerships Manager','A148','2025-03-17T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON130','Dev Menon','Brand Marketing Lead','A065','2025-01-20T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON007','Kavya Bhat','Partnerships Manager','A004','2025-01-15T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON128','Aarav Menon','Brand Marketing Lead','A064','2025-03-29T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON003','Anika Bhat','Partnerships Manager','A002','2025-01-15T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON023','Diya Das','Partnerships Manager','A012','2025-01-24T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON233','Yash Shah','Partnerships Manager','A143','2025-02-10T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON102','Priya Kapoor','Brand Marketing Lead','A051','2025-03-13T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON232','Vikram Shah','Partnerships Manager','A142','2025-02-03T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON026','Kiran Das','Brand Marketing Lead','A013','2025-01-31T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON243','Meera Sinha','Partnerships Manager','A153','2025-02-05T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON253','Aanya Verma','Partnerships Manager','A163','2025-01-31T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON134','Kiran Menon','Brand Marketing Lead','A067','2025-02-03T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON043','Kavya Gupta','Partnerships Manager','A022','2025-01-19T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON264','Priya Verma','Partnerships Manager','A174','2025-02-02T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON064','Neel Iyer','Brand Marketing Lead','A032','2025-03-02T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON239','Diya Sinha','Partnerships Manager','A149','2025-03-24T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON138','Priya Menon','Brand Marketing Lead','A069','2025-02-17T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON094','Dev Kapoor','Brand Marketing Lead','A047','2025-02-13T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON014','Sana Bhat','Brand Marketing Lead','A007','2025-01-28T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON044','Kiran Gupta','Brand Marketing Lead','A022','2025-01-19T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON104','Sana Kapoor','Brand Marketing Lead','A052','2025-01-19T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON083','Nisha Jain','Partnerships Manager','A042','2025-03-11T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON170','Kiran Patel','Brand Marketing Lead','A085','2025-03-26T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON237','Anika Sinha','Partnerships Manager','A147','2025-03-10T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON042','Ishaan Gupta','Brand Marketing Lead','A021','2025-03-11T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON009','Meera Bhat','Partnerships Manager','A005','2025-01-15T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON215','Yash Sen','Partnerships Manager','A125','2025-03-06T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON241','Kavya Sinha','Partnerships Manager','A151','2025-01-22T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON225','Meera Shah','Partnerships Manager','A135','2025-03-01T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON175','Rohan Patel','Partnerships Manager','A088','2025-01-31T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON033','Tara Das','Partnerships Manager','A017','2025-02-27T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON204','Ishaan Sen','Partnerships Manager','A114','2025-03-04T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON202','Dev Sen','Partnerships Manager','A112','2025-02-18T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON010','Neel Bhat','Brand Marketing Lead','A005','2025-01-15T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON005','Diya Bhat','Partnerships Manager','A003','2025-01-15T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON124','Vikram Malhotra','Brand Marketing Lead','A062','2025-03-15T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON034','Vikram Das','Brand Marketing Lead','A017','2025-02-27T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON060','Ishaan Iyer','Brand Marketing Lead','A030','2025-02-16T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON159','Tara Nair','Partnerships Manager','A080','2025-02-19T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON228','Priya Shah','Partnerships Manager','A138','2025-03-22T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON258','Ishaan Verma','Partnerships Manager','A168','2025-03-07T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON153','Meera Nair','Partnerships Manager','A077','2025-01-29T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON089','Yash Jain','Partnerships Manager','A045','2025-01-30T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON160','Vikram Nair','Brand Marketing Lead','A080','2025-02-19T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON186','Ishaan Rao','Partnerships Manager','A096','2025-03-28T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON171','Meera Patel','Partnerships Manager','A086','2025-01-17T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON180','Zoya Patel','Brand Marketing Lead','A090','2025-02-14T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON246','Priya Sinha','Partnerships Manager','A156','2025-02-26T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON221','Diya Shah','Partnerships Manager','A131','2025-02-01T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON152','Kiran Nair','Brand Marketing Lead','A076','2025-01-22T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON018','Zoya Bhat','Brand Marketing Lead','A009','2025-02-03T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON199','Aanya Sen','Partnerships Manager','A109','2025-01-28T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON196','Vikram Rao','Partnerships Manager','A106','2025-03-23T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON063','Meera Iyer','Partnerships Manager','A032','2025-03-02T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON069','Tara Iyer','Partnerships Manager','A035','2025-01-21T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON039','Anika Gupta','Partnerships Manager','A020','2025-03-08T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON031','Rohan Das','Partnerships Manager','A016','2025-02-21T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON041','Diya Gupta','Partnerships Manager','A021','2025-03-11T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON189','Meera Rao','Partnerships Manager','A099','2025-02-02T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON016','Vikram Bhat','Brand Marketing Lead','A008','2025-01-31T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON164','Aarav Patel','Brand Marketing Lead','A082','2025-03-05T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON087','Tara Jain','Partnerships Manager','A044','2025-01-23T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON269','Meera Rao','Partnerships Manager','A179','2025-03-09T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON057','Anika Iyer','Partnerships Manager','A029','2025-02-09T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON027','Meera Das','Partnerships Manager','A014','2025-02-07T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON040','Dev Gupta','Brand Marketing Lead','A020','2025-03-08T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON122','Sana Malhotra','Brand Marketing Lead','A061','2025-03-08T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON261','Meera Verma','Partnerships Manager','A171','2025-03-28T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON121','Rohan Malhotra','Partnerships Manager','A061','2025-03-08T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON028','Neel Das','Brand Marketing Lead','A014','2025-02-07T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON266','Sana Verma','Partnerships Manager','A176','2025-02-16T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON168','Ishaan Patel','Brand Marketing Lead','A084','2025-03-19T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON227','Nisha Shah','Partnerships Manager','A137','2025-03-15T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON103','Rohan Kapoor','Partnerships Manager','A052','2025-01-19T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON085','Rohan Jain','Partnerships Manager','A043','2025-01-16T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON211','Rohan Sen','Partnerships Manager','A121','2025-02-06T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON093','Anika Kapoor','Partnerships Manager','A047','2025-02-13T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON263','Nisha Verma','Partnerships Manager','A173','2025-01-26T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON231','Tara Shah','Partnerships Manager','A141','2025-01-27T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON099','Meera Kapoor','Partnerships Manager','A050','2025-03-06T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON265','Rohan Verma','Partnerships Manager','A175','2025-02-09T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON249','Tara Sinha','Partnerships Manager','A159','2025-03-19T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON136','Neel Menon','Brand Marketing Lead','A068','2025-02-10T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON224','Kiran Shah','Partnerships Manager','A134','2025-02-22T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON155','Nisha Nair','Partnerships Manager','A078','2025-02-05T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON047','Nisha Gupta','Partnerships Manager','A024','2025-02-02T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON038','Aarav Gupta','Brand Marketing Lead','A019','2025-03-05T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON174','Priya Patel','Brand Marketing Lead','A087','2025-01-24T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON226','Neel Shah','Partnerships Manager','A136','2025-03-08T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON050','Sana Gupta','Brand Marketing Lead','A025','2025-02-09T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON173','Nisha Patel','Partnerships Manager','A087','2025-01-24T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON112','Dev Malhotra','Brand Marketing Lead','A056','2025-02-01T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON145','Aanya Nair','Partnerships Manager','A073','2025-03-17T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON111','Anika Malhotra','Partnerships Manager','A056','2025-02-01T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON006','Ishaan Bhat','Brand Marketing Lead','A003','2025-01-15T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON118','Neel Malhotra','Brand Marketing Lead','A059','2025-02-22T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON161','Yash Nair','Partnerships Manager','A081','2025-02-26T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON056','Aarav Iyer','Brand Marketing Lead','A028','2025-02-02T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON002','Aarav Bhat','Brand Marketing Lead','A001','2025-03-03T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON053','Yash Gupta','Partnerships Manager','A027','2025-02-23T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON148','Dev Nair','Brand Marketing Lead','A074','2025-03-24T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON208','Neel Sen','Partnerships Manager','A118','2025-01-16T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON247','Rohan Sinha','Partnerships Manager','A157','2025-03-05T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON135','Meera Menon','Partnerships Manager','A068','2025-02-10T08:15:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON052','Vikram Gupta','Brand Marketing Lead','A026','2025-02-16T08:20:00+05:30');
INSERT INTO contacts(contact_id,contact_name,job_title,brand_id,created_at) VALUES ('SCON046','Neel Gupta','Brand Marketing Lead','A023','2025-01-26T08:20:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00634','SA0239',NULL,'A114','SCON204','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-06T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00606','SA0226','SI00605','A108','SCON198','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-01-28T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00393','SA0127',NULL,'A073','SCON145','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-24T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00839','SA0327',NULL,'A155','SCON245','SC04','T02','web_inbound','web_inbound','interest_submitted','Initial sponsorship conversation recorded for this contact.','2025-02-21T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00137','SA0037','SI00133','A027','SCON053','SC03','T01','linkedin','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-03-06T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00083','SA0023','SI00081','A016','SCON031','SC05','T05','introduction','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-02-27T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00711','SA0276',NULL,'A127','SCON217','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-04-03T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00809','SA0317','SI00808','A147','SCON237','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-12T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00477','SA0165','SI00476','A086','SCON171','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-01-20T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00016','SA0005','SI00015','A003','SCON005','SC04','T02','web_inbound','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-03-15T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00255','SA0074',NULL,'A049','SCON097','SC06','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-05T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00155','SA0044',NULL,'A030','SCON060','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-01T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00055','SA0015','SI00054','A010','SCON020','SC05','T05','introduction','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-13T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00858','SA0333','SI00857','A161','SCON251','SC05','T05','introduction','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-01-23T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00512','SA0182',NULL,'A092','SCON182','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-02T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00292','SA0086','SI00290','A055','SCON110','SC06','T02','email','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-02-15T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00776','SA0304','SI00775','A140','SCON230','SC03','T01','linkedin','delivered','delivered','Follow-up outreach delivery confirmed.','2025-01-27T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00387','SA0124','SI00386','A071','SCON141','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-17T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00392','SA0126','SI00391','A073','SCON145','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-19T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00131','SA0036','SI00128','A026','SCON051','SC01','T02','email','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-02-25T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00145','SA0040',NULL,'A029','SCON057','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-15T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00226','SA0065',NULL,'A044','SCON087','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-01-24T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00649','SA0246','SI00648','A116','SCON206','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-25T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00110','SA0031',NULL,'A022','SCON043','SC05','T05','introduction','introduction_received','introduced','Initial sponsorship conversation recorded for this contact.','2025-03-15T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00691','SA0266',NULL,'A124','SCON214','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-06T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00397','SA0129',NULL,'A074','SCON147','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-26T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00282','SA0082','SI00281','A054','SCON107','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-02T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00454','SA0154','SI00453','A082','SCON163','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-19T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00120','SA0033','SI00118','A024','SCON047','SC02','T01','introduction','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-02-26T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00750','SA0294',NULL,'A135','SCON225','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-03T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00365','SA0114',NULL,'A068','SCON135','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-24T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00276','SA0080','SI00273','A052','SCON103','SC06','T02','email','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-01-22T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00441','SA0148','SI00440','A080','SCON160','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-05T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00221','SA0063','SI00218','A042','SCON083','SC03','T01','linkedin','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-03-14T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00450','SA0152','SI00449','A082','SCON163','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-07T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00118','SA0033',NULL,'A024','SCON047','SC02','T01','introduction','introduction_received','introduced','Initial sponsorship conversation recorded for this contact.','2025-02-24T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00132','SA0036','SI00128','A026','SCON051','SC01','T02','email','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-02-26T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00284','SA0083','SI00283','A054','SCON107','SC03','T01','linkedin','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-07T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00624','SA0234','SI00623','A111','SCON201','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-25T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00757','SA0297','SI00756','A136','SCON226','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-10T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00823','SA0322','SI00820','A150','SCON240','SC03','T01','linkedin','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-01-24T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00852','SA0331','SI00851','A159','SCON249','SC04','T02','web_inbound','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-03-24T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00590','SA0218','SI00589','A105','SCON195','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-30T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00253','SA0073',NULL,'A049','SCON097','SC06','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-28T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00227','SA0065','SI00226','A044','SCON087','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-01-24T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00463','SA0159',NULL,'A084','SCON167','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-26T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00217','SA0062','SI00213','A041','SCON081','SC01','T02','email','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-03-08T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00948','SA0369','SI00947','A180','SCON270','SC06','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-23T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00599','SA0223',NULL,'A107','SCON197','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-04-06T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00562','SA0205','SI00561','A100','SCON190','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-23T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00196','SA0055','SI00193','A038','SCON075','SC01','T02','email','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-02-14T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00500','SA0176','SI00499','A090','SCON179','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-21T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00264','SA0077','SI00262','A050','SCON100','SC01','T02','email','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-03-13T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00505','SA0178','SI00503','A090','SCON180','SC01','T02','email','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-02-22T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00256','SA0074','SI00255','A049','SCON097','SC06','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-05T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00328','SA0098','SI00326','A062','SCON123','SC01','T02','email','replied','not_interested','Contact declined and requested no more messages to this contact.','2025-03-20T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00373','SA0118',NULL,'A070','SCON139','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-26T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00398','SA0129','SI00397','A074','SCON147','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-26T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00402','SA0131','SI00401','A074','SCON147','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-04-07T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00041','SA0011','SI00038','A007','SCON013','SC05','T05','introduction','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-02-01T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00789','SA0309','SI00788','A143','SCON233','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-12T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00078','SA0021','SI00075','A015','SCON029','SC02','T01','introduction','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-02-25T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00366','SA0114','SI00365','A068','SCON135','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-24T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00942','SA0366','SI00941','A179','SCON269','SC06','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-16T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00445','SA0150',NULL,'A081','SCON161','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-05T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00913','SA0353','SI00912','A174','SCON264','SC06','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-09T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00271','SA0079','SI00268','A051','SCON101','SC03','T01','linkedin','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-03-16T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00073','SA0020','SI00071','A014','SCON027','SC04','T02','web_inbound','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-02-21T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00113','SA0031','SI00110','A022','SCON043','SC05','T05','introduction','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-03-18T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00695','SA0268',NULL,'A125','SCON215','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-08T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00560','SA0204','SI00559','A100','SCON190','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-23T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00211','SA0061','SI00210','A040','SCON080','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-10T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00076','SA0021','SI00075','A015','SCON029','SC02','T01','introduction','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-23T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00345','SA0105','SI00344','A065','SCON129','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-01-27T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00822','SA0322','SI00820','A150','SCON240','SC03','T01','linkedin','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-01-23T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00121','SA0033','SI00118','A024','SCON047','SC02','T01','introduction','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-02-27T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00635','SA0239','SI00634','A114','SCON204','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-06T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00159','SA0045','SI00158','A031','SCON061','SC06','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-24T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00568','SA0208',NULL,'A101','SCON191','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-02T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00260','SA0076','SI00259','A050','SCON099','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-07T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00774','SA0303','SI00773','A140','SCON230','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-01-22T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00647','SA0245','SI00646','A116','SCON206','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-20T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00165','SA0046','SI00163','A032','SCON063','SC01','T02','email','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-03-04T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00421','SA0139','SI00418','A077','SCON153','SC01','T02','email','opt_out','do_not_contact','Opt-out applies to this contact, not automatically to all people at the brand.','2025-02-03T11:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00917','SA0355','SI00916','A175','SCON265','SC06','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-11T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00543','SA0197',NULL,'A097','SCON187','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-02T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00527','SA0189','SI00526','A094','SCON184','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-21T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00045','SA0012','SI00042','A008','SCON015','SC04','T02','web_inbound','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-02-04T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00755','SA0296','SI00754','A135','SCON225','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-15T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00558','SA0203','SI00557','A100','SCON190','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-16T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00850','SA0330','SI00847','A158','SCON248','SC04','T02','web_inbound','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-03-19T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00616','SA0231','SI00615','A110','SCON200','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-06T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00683','SA0262',NULL,'A123','SCON213','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-22T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00880','SA0339','SI00877','A167','SCON257','SC05','T05','introduction','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-03-07T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00018','SA0005','SI00015','A003','SCON005','SC04','T02','web_inbound','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-03-17T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00487','SA0170','SI00486','A087','SCON173','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-07T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00404','SA0132','SI00403','A075','SCON149','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-01-20T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00875','SA0338','SI00873','A166','SCON256','SC05','T05','introduction','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-02-27T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00642','SA0243',NULL,'A115','SCON205','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-18T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00442','SA0148','SI00440','A080','SCON160','SC03','T01','linkedin','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-03-07T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00709','SA0275',NULL,'A127','SCON217','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-27T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00556','SA0202','SI00555','A100','SCON190','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-11T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00520','SA0186',NULL,'A093','SCON183','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-14T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00775','SA0304',NULL,'A140','SCON230','SC03','T01','linkedin','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-01-27T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00350','SA0107','SI00348','A065','SCON130','SC01','T02','email','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-01-28T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00266','SA0078','SI00265','A050','SCON100','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-19T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00488','SA0171',NULL,'A088','SCON175','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-02T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00208','SA0060','SI00207','A040','SCON080','SC06','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-02T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00517','SA0184','SI00516','A092','SCON182','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-14T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00281','SA0082',NULL,'A054','SCON107','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-02T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00610','SA0228','SI00609','A109','SCON199','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-01-30T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00698','SA0269','SI00697','A125','SCON215','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-13T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00925','SA0359','SI00924','A176','SCON266','SC06','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-23T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00703','SA0272',NULL,'A126','SCON216','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-20T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00101','SA0028',NULL,'A020','SCON040','SC04','T02','web_inbound','web_inbound','interest_submitted','Initial sponsorship conversation recorded for this contact.','2025-03-13T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00043','SA0012','SI00042','A008','SCON015','SC04','T02','web_inbound','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-02T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00833','SA0325','SI00831','A153','SCON243','SC04','T02','web_inbound','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-02-11T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00123','SA0034','SI00122','A025','SCON049','SC05','T05','introduction','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-03-04T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00277','SA0080','SI00273','A052','SCON103','SC06','T02','email','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-01-23T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00686','SA0263','SI00685','A123','SCON213','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-27T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00185','SA0053','SI00183','A036','SCON071','SC03','T01','linkedin','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-01-30T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00480','SA0167',NULL,'A086','SCON171','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-01T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00921','SA0357','SI00920','A175','SCON265','SC06','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-23T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00787','SA0308','SI00785','A142','SCON232','SC03','T01','linkedin','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-02-08T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00909','SA0351','SI00908','A173','SCON263','SC06','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-09T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00576','SA0212',NULL,'A103','SCON193','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-04T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00748','SA0293',NULL,'A134','SCON224','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-08T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00935','SA0363',NULL,'A178','SCON268','SC06','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-09T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00472','SA0163','SI00471','A085','SCON169','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-04-09T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00585','SA0216',NULL,'A105','SCON195','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-18T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00244','SA0071','SI00243','A047','SCON093','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-14T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00187','SA0053','SI00183','A036','SCON071','SC03','T01','linkedin','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-02-01T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00348','SA0107',NULL,'A065','SCON130','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-01-26T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00927','SA0360','SI00926','A176','SCON266','SC06','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-02T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00793','SA0311','SI00792','A143','SCON233','SC03','T01','linkedin','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-24T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00470','SA0162','SI00469','A085','SCON169','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-04-02T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00060','SA0017','SI00059','A011','SCON021','SC04','T02','web_inbound','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-11T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00289','SA0085','SI00287','A055','SCON109','SC06','T02','email','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-02-10T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00714','SA0277','SI00713','A128','SCON218','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-29T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00832','SA0325','SI00831','A153','SCON243','SC04','T02','web_inbound','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-10T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00627','SA0235','SI00625','A112','SCON202','SC01','T02','email','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-23T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00376','SA0119','SI00375','A070','SCON139','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-03T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00448','SA0151','SI00447','A081','SCON161','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-12T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00866','SA0335','SI00865','A163','SCON253','SC05','T05','introduction','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-05T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00877','SA0339',NULL,'A167','SCON257','SC05','T05','introduction','introduction_received','introduced','Initial sponsorship conversation recorded for this contact.','2025-03-02T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00332','SA0100',NULL,'A063','SCON125','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-29T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00762','SA0299','SI00761','A137','SCON227','SC03','T01','linkedin','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-22T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00429','SA0143','SI00428','A079','SCON157','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-14T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00161','SA0045','SI00158','A031','SCON061','SC06','T02','email','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-02-26T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00631','SA0237','SI00630','A113','SCON203','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-04T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00564','SA0206',NULL,'A101','SCON191','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-18T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00867','SA0335','SI00865','A163','SCON253','SC05','T05','introduction','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-02-06T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00572','SA0210',NULL,'A102','SCON192','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-02T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00333','SA0100','SI00332','A063','SCON125','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-29T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00246','SA0071','SI00243','A047','SCON093','SC01','T02','email','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-02-16T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00519','SA0185','SI00518','A093','SCON183','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-09T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00205','SA0059','SI00204','A040','SCON079','SC06','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-26T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00417','SA0138','SI00416','A076','SCON151','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-05T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00326','SA0098',NULL,'A062','SCON123','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-17T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00740','SA0289',NULL,'A133','SCON223','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-22T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00023','SA0007','SI00022','A004','SCON007','SC02','T01','introduction','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-01-31T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00524','SA0188',NULL,'A094','SCON184','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-16T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00531','SA0191','SI00530','A095','SCON185','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-23T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00826','SA0323','SI00825','A151','SCON241','SC04','T02','web_inbound','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-01-27T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00042','SA0012',NULL,'A008','SCON015','SC04','T02','web_inbound','web_inbound','interest_submitted','Initial sponsorship conversation recorded for this contact.','2025-02-01T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00837','SA0326','SI00835','A154','SCON244','SC04','T02','web_inbound','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-02-18T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00425','SA0141','SI00424','A078','SCON155','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-12T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00081','SA0023',NULL,'A016','SCON031','SC05','T05','introduction','introduction_received','introduced','Initial sponsorship conversation recorded for this contact.','2025-02-25T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00777','SA0305',NULL,'A140','SCON230','SC03','T01','linkedin','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-03T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00030','SA0008','SI00026','A005','SCON009','SC03','T01','linkedin','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-02-12T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00278','SA0081',NULL,'A053','SCON105','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-01-26T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00449','SA0152',NULL,'A082','SCON163','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-07T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00811','SA0318',NULL,'A148','SCON238','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-19T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00656','SA0250',NULL,'A117','SCON207','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-04-08T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00273','SA0080',NULL,'A052','SCON103','SC06','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-01-20T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00800','SA0313','SI00799','A145','SCON235','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-26T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00494','SA0173','SI00493','A089','SCON177','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-14T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00334','SA0101',NULL,'A063','SCON125','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-04-05T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00668','SA0256',NULL,'A119','SCON209','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-06T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00929','SA0361','SI00928','A177','SCON267','SC06','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-25T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00508','SA0180',NULL,'A091','SCON181','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-28T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00193','SA0055',NULL,'A038','SCON075','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-12T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00849','SA0330','SI00847','A158','SCON248','SC04','T02','web_inbound','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-03-18T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00173','SA0049',NULL,'A034','SCON067','SC06','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-01-25T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00578','SA0213',NULL,'A103','SCON193','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-09T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00819','SA0321','SI00818','A149','SCON239','SC03','T01','linkedin','delivered','delivered','Follow-up outreach delivery confirmed.','2025-04-07T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00812','SA0318','SI00811','A148','SCON238','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-19T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00674','SA0258','SI00673','A121','SCON211','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-08T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00588','SA0217','SI00587','A105','SCON195','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-23T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00745','SA0291','SI00744','A134','SCON224','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-24T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00301','SA0088','SI00298','A057','SCON113','SC03','T01','linkedin','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-02-25T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00346','SA0106',NULL,'A065','SCON129','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-03T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00936','SA0363','SI00935','A178','SCON268','SC06','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-09T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00732','SA0286',NULL,'A131','SCON221','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-15T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00337','SA0102','SI00336','A063','SCON126','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-04-05T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00735','SA0287','SI00734','A132','SCON222','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-10T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00436','SA0146','SI00434','A080','SCON159','SC01','T02','email','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-24T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00807','SA0316','SI00806','A146','SCON236','SC03','T01','linkedin','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-17T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00924','SA0359',NULL,'A176','SCON266','SC06','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-23T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00664','SA0254',NULL,'A119','SCON209','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-01-25T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00422','SA0140',NULL,'A078','SCON155','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-07T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00391','SA0126',NULL,'A073','SCON145','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-19T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00215','SA0062','SI00213','A041','SCON081','SC01','T02','email','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-03-06T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00130','SA0036','SI00128','A026','SCON051','SC01','T02','email','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-24T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00400','SA0130','SI00399','A074','SCON147','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-31T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00025','SA0007','SI00022','A004','SCON007','SC02','T01','introduction','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-02-02T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00848','SA0330','SI00847','A158','SCON248','SC04','T02','web_inbound','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-03-17T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00657','SA0250','SI00656','A117','SCON207','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-04-08T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00475','SA0164','SI00473','A085','SCON170','SC01','T02','email','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-04-03T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00024','SA0007','SI00022','A004','SCON007','SC02','T01','introduction','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-02-01T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00637','SA0240','SI00636','A114','SCON204','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-11T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00427','SA0142','SI00426','A078','SCON155','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-19T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00753','SA0295','SI00752','A135','SCON225','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-08T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00612','SA0229','SI00611','A109','SCON199','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-04T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00490','SA0171','SI00488','A088','SCON175','SC01','T02','email','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-02-05T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00027','SA0008','SI00026','A005','SCON009','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-09T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00771','SA0302','SI00770','A139','SCON229','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-31T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00314','SA0094','SI00313','A059','SCON117','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-08T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00876','SA0338','SI00873','A166','SCON256','SC05','T05','introduction','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-02-28T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00248','SA0072',NULL,'A048','SCON095','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-21T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00198','SA0056',NULL,'A039','SCON077','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-19T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00742','SA0290',NULL,'A133','SCON223','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-01T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00911','SA0352','SI00910','A174','SCON264','SC06','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-04T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00192','SA0054','SI00188','A037','SCON073','SC06','T02','email','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-02-08T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00002','SA0001','SI00001','A001','SCON001','SC02','T01','introduction','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-03-04T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00049','SA0013','SI00046','A009','SCON017','SC02','T01','introduction','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-02-07T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00474','SA0164','SI00473','A085','SCON170','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-04-01T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00780','SA0306','SI00779','A140','SCON230','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-03T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00772','SA0302','SI00770','A139','SCON229','SC03','T01','linkedin','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-04-03T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00443','SA0149',NULL,'A081','SCON161','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-28T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00156','SA0044','SI00155','A030','SCON060','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-01T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00036','SA0010','SI00034','A006','SCON011','SC05','T05','introduction','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-02-16T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00252','SA0072','SI00248','A048','SCON095','SC03','T01','linkedin','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-02-24T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00884','SA0341','SI00883','A169','SCON259','SC05','T05','introduction','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-03-19T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00005','SA0002',NULL,'A001','SCON002','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-15T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00355','SA0109',NULL,'A067','SCON133','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-05T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00489','SA0171','SI00488','A088','SCON175','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-02T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00230','SA0067',NULL,'A044','SCON087','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-05T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00725','SA0282','SI00724','A130','SCON220','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-01T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00139','SA0038','SI00138','A028','SCON055','SC06','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-03T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00707','SA0274',NULL,'A127','SCON217','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-22T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00401','SA0131',NULL,'A074','SCON147','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-04-07T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00814','SA0319',NULL,'A149','SCON239','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-26T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00380','SA0121','SI00379','A070','SCON140','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-02T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00899','SA0346','SI00895','A172','SCON262','SC06','T02','email','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-02-13T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00163','SA0046',NULL,'A032','SCON063','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-03T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00511','SA0181','SI00510','A091','SCON181','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-07T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00418','SA0139',NULL,'A077','SCON153','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-01-31T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00615','SA0231',NULL,'A110','SCON200','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-06T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00723','SA0281','SI00722','A130','SCON220','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-01-27T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00138','SA0038',NULL,'A028','SCON055','SC06','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-03T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00219','SA0063','SI00218','A042','SCON083','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-12T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00349','SA0107','SI00348','A065','SCON130','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-01-26T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00694','SA0267','SI00693','A124','SCON214','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-13T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00749','SA0293','SI00748','A134','SCON224','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-08T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00583','SA0215','SI00582','A104','SCON194','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-11T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00609','SA0228',NULL,'A109','SCON199','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-01-30T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00567','SA0207','SI00566','A101','SCON191','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-23T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00105','SA0029','SI00103','A020','SCON040','SC03','T01','linkedin','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-03-23T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00164','SA0046','SI00163','A032','SCON063','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-03T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00482','SA0168',NULL,'A087','SCON173','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-01-26T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00640','SA0242',NULL,'A115','SCON205','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-13T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00374','SA0118','SI00373','A070','SCON139','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-26T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00497','SA0175',NULL,'A090','SCON179','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-16T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00019','SA0006',NULL,'A003','SCON006','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-26T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00381','SA0121','SI00379','A070','SCON140','SC01','T02','email','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-03-04T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00468','SA0161','SI00467','A085','SCON169','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-28T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00167','SA0046','SI00163','A032','SCON063','SC01','T02','email','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-03-06T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00189','SA0054','SI00188','A037','SCON073','SC06','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-05T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00031','SA0009',NULL,'A005','SCON010','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-13T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00555','SA0202',NULL,'A100','SCON190','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-11T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00258','SA0075','SI00257','A049','SCON097','SC06','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-12T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00004','SA0001','SI00001','A001','SCON001','SC02','T01','introduction','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-03-06T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00871','SA0337',NULL,'A165','SCON255','SC05','T05','introduction','introduction_received','introduced','Initial sponsorship conversation recorded for this contact.','2025-02-16T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00017','SA0005','SI00015','A003','SCON005','SC04','T02','web_inbound','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-03-16T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00053','SA0014','SI00050','A010','SCON019','SC05','T05','introduction','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-02-10T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00645','SA0244','SI00644','A115','SCON205','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-25T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00388','SA0125',NULL,'A072','SCON143','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-12T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00239','SA0070','SI00238','A046','SCON091','SC06','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-07T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00462','SA0158','SI00461','A084','SCON167','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-21T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00052','SA0014','SI00050','A010','SCON019','SC05','T05','introduction','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-02-09T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00937','SA0364',NULL,'A178','SCON268','SC06','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-16T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00104','SA0029','SI00103','A020','SCON040','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-21T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00847','SA0330',NULL,'A158','SCON248','SC04','T02','web_inbound','web_inbound','interest_submitted','Initial sponsorship conversation recorded for this contact.','2025-03-14T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00904','SA0349',NULL,'A173','SCON263','SC06','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-01-28T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00245','SA0071','SI00243','A047','SCON093','SC01','T02','email','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-15T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00114','SA0032',NULL,'A023','SCON045','SC04','T02','web_inbound','web_inbound','interest_submitted','Initial sponsorship conversation recorded for this contact.','2025-02-17T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00713','SA0277',NULL,'A128','SCON218','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-29T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00536','SA0194',NULL,'A096','SCON186','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-30T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00362','SA0112','SI00361','A068','SCON135','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-12T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00320','SA0096','SI00318','A060','SCON120','SC01','T02','email','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-03-09T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00133','SA0037',NULL,'A027','SCON053','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-03T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00779','SA0306',NULL,'A140','SCON230','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-03T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00236','SA0069','SI00235','A045','SCON090','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-04T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00044','SA0012','SI00042','A008','SCON015','SC04','T02','web_inbound','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-02-03T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00247','SA0071','SI00243','A047','SCON093','SC01','T02','email','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-02-17T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00579','SA0213','SI00578','A103','SCON193','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-09T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00082','SA0023','SI00081','A016','SCON031','SC05','T05','introduction','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-26T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00213','SA0062',NULL,'A041','SCON081','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-05T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00597','SA0222',NULL,'A107','SCON197','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-04-01T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00188','SA0054',NULL,'A037','SCON073','SC06','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-05T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00241','SA0070','SI00238','A046','SCON091','SC06','T02','email','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-02-09T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00299','SA0088','SI00298','A057','SCON113','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-23T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00444','SA0149','SI00443','A081','SCON161','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-28T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00630','SA0237',NULL,'A113','SCON203','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-04T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00184','SA0053','SI00183','A036','SCON071','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-01-29T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00405','SA0133',NULL,'A075','SCON149','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-01-25T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00718','SA0279',NULL,'A129','SCON219','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-01-25T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00706','SA0273','SI00705','A126','SCON216','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-27T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00571','SA0209','SI00570','A102','SCON192','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-25T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00340','SA0103','SI00339','A064','SCON127','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-31T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00934','SA0362','SI00933','A178','SCON268','SC06','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-04T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00919','SA0356','SI00918','A175','SCON265','SC06','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-16T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00586','SA0216','SI00585','A105','SCON195','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-18T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00518','SA0185',NULL,'A093','SCON183','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-09T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00589','SA0218',NULL,'A105','SCON195','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-30T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00672','SA0257','SI00670','A120','SCON210','SC01','T02','email','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-02-04T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00481','SA0167','SI00480','A086','SCON171','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-01T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00423','SA0140','SI00422','A078','SCON155','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-07T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00636','SA0240',NULL,'A114','SCON204','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-11T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00565','SA0206','SI00564','A101','SCON191','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-18T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00903','SA0348','SI00902','A172','SCON262','SC06','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-02T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00107','SA0030','SI00106','A021','SCON041','SC02','T01','introduction','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-03-13T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00545','SA0198',NULL,'A098','SCON188','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-01-28T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00529','SA0190','SI00528','A094','SCON184','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-28T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00708','SA0274','SI00707','A127','SCON217','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-22T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00218','SA0063',NULL,'A042','SCON083','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-12T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00265','SA0078',NULL,'A050','SCON100','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-19T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00095','SA0026','SI00093','A019','SCON037','SC05','T05','introduction','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-03-08T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00286','SA0084','SI00285','A054','SCON107','SC03','T01','linkedin','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-14T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00514','SA0183',NULL,'A092','SCON182','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-07T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00194','SA0055','SI00193','A038','SCON075','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-12T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00305','SA0090',NULL,'A058','SCON115','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-22T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00054','SA0015',NULL,'A010','SCON020','SC05','T05','introduction','introduction_received','introduced','Initial sponsorship conversation recorded for this contact.','2025-02-11T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00261','SA0076','SI00259','A050','SCON099','SC01','T02','email','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-03-08T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00302','SA0088','SI00298','A057','SCON113','SC03','T01','linkedin','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-02-26T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00486','SA0170',NULL,'A087','SCON173','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-07T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00820','SA0322',NULL,'A150','SCON240','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-01-20T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00891','SA0344',NULL,'A171','SCON261','SC06','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-04-04T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00324','SA0097','SI00323','A061','SCON121','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-10T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00516','SA0184',NULL,'A092','SCON182','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-14T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00499','SA0176',NULL,'A090','SCON179','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-21T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00181','SA0052','SI00180','A035','SCON070','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-01-26T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00859','SA0333','SI00857','A161','SCON251','SC05','T05','introduction','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-01-24T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00798','SA0312','SI00794','A144','SCON234','SC03','T01','linkedin','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-02-24T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00868','SA0335','SI00865','A163','SCON253','SC05','T05','introduction','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-02-07T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00770','SA0302',NULL,'A139','SCON229','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-31T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00094','SA0026','SI00093','A019','SCON037','SC05','T05','introduction','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-03-07T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00747','SA0292','SI00746','A134','SCON224','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-01T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00359','SA0111',NULL,'A067','SCON133','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-17T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00842','SA0328','SI00841','A156','SCON246','SC04','T02','web_inbound','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-03-03T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00542','SA0196','SI00541','A097','SCON187','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-01-26T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00411','SA0135','SI00409','A075','SCON150','SC01','T02','email','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-01-26T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00100','SA0027','SI00097','A020','SCON039','SC04','T02','web_inbound','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-03-12T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00294','SA0087','SI00293','A056','SCON111','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-16T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00389','SA0125','SI00388','A072','SCON143','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-12T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00618','SA0231','SI00615','A110','SCON200','SC01','T02','email','opt_out','do_not_contact','Opt-out applies to this contact, not automatically to all people at the brand.','2025-02-09T11:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00170','SA0047','SI00168','A033','SCON065','SC03','T01','linkedin','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-03-11T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00786','SA0308','SI00785','A142','SCON232','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-05T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00075','SA0021',NULL,'A015','SCON029','SC02','T01','introduction','introduction_received','introduced','Initial sponsorship conversation recorded for this contact.','2025-02-22T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00242','SA0070','SI00238','A046','SCON091','SC06','T02','email','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-02-10T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00502','SA0177','SI00501','A090','SCON179','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-28T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00613','SA0230',NULL,'A109','SCON199','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-11T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00734','SA0287',NULL,'A132','SCON222','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-10T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00730','SA0285',NULL,'A131','SCON221','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-08T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00250','SA0072','SI00248','A048','SCON095','SC03','T01','linkedin','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-22T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00050','SA0014',NULL,'A010','SCON019','SC05','T05','introduction','introduction_received','introduced','Initial sponsorship conversation recorded for this contact.','2025-02-07T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00300','SA0088','SI00298','A057','SCON113','SC03','T01','linkedin','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-24T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00729','SA0284','SI00728','A131','SCON221','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-03T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00369','SA0116',NULL,'A069','SCON137','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-24T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00669','SA0256','SI00668','A119','SCON209','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-06T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00816','SA0320',NULL,'A149','SCON239','SC03','T01','linkedin','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-31T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00190','SA0054','SI00188','A037','SCON073','SC06','T02','email','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-06T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00946','SA0368','SI00945','A180','SCON270','SC06','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-18T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00331','SA0099','SI00330','A063','SCON125','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-24T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00020','SA0006','SI00019','A003','SCON006','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-26T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00553','SA0201','SI00551','A099','SCON189','SC01','T02','email','replied','not_interested','Contact declined and requested no more messages to this contact.','2025-02-07T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00352','SA0108','SI00351','A066','SCON131','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-01-29T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00204','SA0059',NULL,'A040','SCON079','SC06','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-26T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00878','SA0339','SI00877','A167','SCON257','SC05','T05','introduction','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-03-05T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00510','SA0181',NULL,'A091','SCON181','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-07T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00712','SA0276','SI00711','A127','SCON217','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-04-03T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00530','SA0191',NULL,'A095','SCON185','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-23T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00456','SA0155','SI00455','A083','SCON165','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-14T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00323','SA0097',NULL,'A061','SCON121','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-10T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00930','SA0361','SI00928','A177','SCON267','SC06','T02','email','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-28T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00062','SA0017','SI00059','A011','SCON021','SC04','T02','web_inbound','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-02-13T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00784','SA0307','SI00782','A141','SCON231','SC03','T01','linkedin','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-01T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00887','SA0342',NULL,'A170','SCON260','SC05','T05','introduction','introduction_received','introduced','Initial sponsorship conversation recorded for this contact.','2025-03-23T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00224','SA0064','SI00223','A043','SCON085','SC06','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-01-20T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00853','SA0331','SI00851','A159','SCON249','SC04','T02','web_inbound','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-03-25T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00765','SA0301',NULL,'A138','SCON228','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-24T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00420','SA0139','SI00418','A077','SCON153','SC01','T02','email','replied','not_interested','Contact declined and requested no more messages to this contact.','2025-02-03T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00522','SA0187',NULL,'A093','SCON183','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-21T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00089','SA0025',NULL,'A018','SCON035','SC02','T01','introduction','introduction_received','introduced','Initial sponsorship conversation recorded for this contact.','2025-03-03T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00375','SA0119',NULL,'A070','SCON139','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-03T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00715','SA0277','SI00713','A128','SCON218','SC01','T02','email','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-04-01T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00719','SA0279','SI00718','A129','SCON219','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-01-25T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00692','SA0266','SI00691','A124','SCON214','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-06T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00162','SA0045','SI00158','A031','SCON061','SC06','T02','email','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-02-27T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00407','SA0134',NULL,'A075','SCON149','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-01T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00551','SA0201',NULL,'A099','SCON189','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-04T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00831','SA0325',NULL,'A153','SCON243','SC04','T02','web_inbound','web_inbound','interest_submitted','Initial sponsorship conversation recorded for this contact.','2025-02-07T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00197','SA0055','SI00193','A038','SCON075','SC01','T02','email','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-02-15T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00738','SA0288',NULL,'A133','SCON223','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-17T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00431','SA0144','SI00430','A079','SCON157','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-19T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00458','SA0156','SI00457','A083','SCON165','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-19T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00001','SA0001',NULL,'A001','SCON001','SC02','T01','introduction','introduction_received','introduced','Initial sponsorship conversation recorded for this contact.','2025-03-03T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00885','SA0341','SI00883','A169','SCON259','SC05','T05','introduction','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-03-20T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00336','SA0102',NULL,'A063','SCON126','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-04-05T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00330','SA0099',NULL,'A063','SCON125','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-24T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00652','SA0248',NULL,'A117','SCON207','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-27T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00379','SA0121',NULL,'A070','SCON140','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-02T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00065','SA0018','SI00063','A012','SCON023','SC02','T01','introduction','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-02-15T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00696','SA0268','SI00695','A125','SCON215','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-08T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00704','SA0272','SI00703','A126','SCON216','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-20T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00191','SA0054','SI00188','A037','SCON073','SC06','T02','email','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-02-07T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00744','SA0291',NULL,'A134','SCON224','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-24T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00127','SA0035','SI00126','A025','SCON050','SC05','T05','introduction','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-03-09T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00743','SA0290','SI00742','A133','SCON223','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-01T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00905','SA0349','SI00904','A173','SCON263','SC06','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-01-28T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00149','SA0042',NULL,'A030','SCON059','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-17T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00414','SA0137',NULL,'A076','SCON151','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-01-29T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00343','SA0104','SI00342','A065','SCON129','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-01-22T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00561','SA0205',NULL,'A100','SCON190','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-23T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00492','SA0172','SI00491','A089','SCON177','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-09T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00689','SA0265',NULL,'A124','SCON214','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-01T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00169','SA0047','SI00168','A033','SCON065','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-10T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00029','SA0008','SI00026','A005','SCON009','SC03','T01','linkedin','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-02-11T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00358','SA0110','SI00357','A067','SCON133','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-10T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00591','SA0219',NULL,'A106','SCON196','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-25T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00014','SA0004','SI00012','A002','SCON004','SC03','T01','linkedin','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-02-09T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00629','SA0236','SI00628','A113','SCON203','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-27T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00534','SA0193',NULL,'A095','SCON185','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-04-04T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00415','SA0137','SI00414','A076','SCON151','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-01-29T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00687','SA0264',NULL,'A123','SCON213','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-06T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00493','SA0173',NULL,'A089','SCON177','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-14T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00325','SA0097','SI00323','A061','SCON121','SC01','T02','email','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-03-13T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00684','SA0262','SI00683','A123','SCON213','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-22T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00836','SA0326','SI00835','A154','SCON244','SC04','T02','web_inbound','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-17T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00006','SA0002','SI00005','A001','SCON002','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-15T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00275','SA0080','SI00273','A052','SCON103','SC06','T02','email','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-01-21T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00617','SA0231','SI00615','A110','SCON200','SC01','T02','email','replied','not_interested','Contact declined and requested no more messages to this contact.','2025-02-09T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00736','SA0287','SI00734','A132','SCON222','SC01','T02','email','replied','not_interested','Contact declined and requested no more messages to this contact.','2025-02-13T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00658','SA0251',NULL,'A118','SCON208','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-01-20T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00068','SA0019','SI00067','A013','SCON025','SC05','T05','introduction','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-17T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00596','SA0221','SI00595','A106','SCON196','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-04-06T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00912','SA0353',NULL,'A174','SCON264','SC06','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-09T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00399','SA0130',NULL,'A074','SCON147','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-31T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00178','SA0051','SI00177','A035','SCON069','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-01-22T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00056','SA0016',NULL,'A010','SCON020','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-19T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00058','SA0016','SI00056','A010','SCON020','SC03','T01','linkedin','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-02-21T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00003','SA0001','SI00001','A001','SCON001','SC02','T01','introduction','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-03-05T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00841','SA0328',NULL,'A156','SCON246','SC04','T02','web_inbound','web_inbound','interest_submitted','Initial sponsorship conversation recorded for this contact.','2025-02-28T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00830','SA0324','SI00829','A152','SCON242','SC04','T02','web_inbound','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-02-03T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00327','SA0098','SI00326','A062','SCON123','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-17T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00459','SA0157',NULL,'A083','SCON165','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-26T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00710','SA0275','SI00709','A127','SCON217','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-27T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00667','SA0255','SI00666','A119','SCON209','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-01-30T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00360','SA0111','SI00359','A067','SCON133','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-17T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00177','SA0051',NULL,'A035','SCON069','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-01-22T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00484','SA0169',NULL,'A087','SCON173','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-01-31T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00270','SA0079','SI00268','A051','SCON101','SC03','T01','linkedin','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-03-15T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00908','SA0351',NULL,'A173','SCON263','SC06','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-09T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00316','SA0095','SI00315','A060','SCON119','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-03T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00312','SA0093','SI00311','A059','SCON117','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-01T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00032','SA0009','SI00031','A005','SCON010','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-13T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00758','SA0297','SI00756','A136','SCON226','SC03','T01','linkedin','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-03-13T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00254','SA0073','SI00253','A049','SCON097','SC06','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-28T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00341','SA0103','SI00339','A064','SCON127','SC01','T02','email','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-04-03T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00116','SA0032','SI00114','A023','SCON045','SC04','T02','web_inbound','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-02-19T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00783','SA0307','SI00782','A141','SCON231','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-01-29T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00447','SA0151',NULL,'A081','SCON161','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-12T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00872','SA0337','SI00871','A165','SCON255','SC05','T05','introduction','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-19T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00232','SA0068',NULL,'A045','SCON089','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-01-31T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00168','SA0047',NULL,'A033','SCON065','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-10T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00074','SA0020','SI00071','A014','SCON027','SC04','T02','web_inbound','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-02-22T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00372','SA0117','SI00371','A069','SCON137','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-03T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00902','SA0348',NULL,'A172','SCON262','SC06','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-02T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00249','SA0072','SI00248','A048','SCON095','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-21T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00670','SA0257',NULL,'A120','SCON210','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-01T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00746','SA0292',NULL,'A134','SCON224','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-01T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00818','SA0321',NULL,'A149','SCON239','SC03','T01','linkedin','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-04-07T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00584','SA0215','SI00582','A104','SCON194','SC01','T02','email','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-03-14T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00318','SA0096',NULL,'A060','SCON120','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-08T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00614','SA0230','SI00613','A109','SCON199','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-11T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00457','SA0156',NULL,'A083','SCON165','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-19T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00151','SA0042','SI00149','A030','SCON059','SC03','T01','linkedin','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-02-18T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00923','SA0358','SI00922','A176','SCON266','SC06','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-18T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00209','SA0060','SI00207','A040','SCON080','SC06','T02','email','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-03-04T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00394','SA0127','SI00393','A073','SCON145','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-24T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00093','SA0026',NULL,'A019','SCON037','SC05','T05','introduction','introduction_received','introduced','Initial sponsorship conversation recorded for this contact.','2025-03-06T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00778','SA0305','SI00777','A140','SCON230','SC03','T01','linkedin','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-03T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00728','SA0284',NULL,'A131','SCON221','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-03T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00361','SA0112',NULL,'A068','SCON135','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-12T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00013','SA0004','SI00012','A002','SCON004','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-07T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00874','SA0338','SI00873','A166','SCON256','SC05','T05','introduction','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-26T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00888','SA0342','SI00887','A170','SCON260','SC05','T05','introduction','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-03-26T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00621','SA0233',NULL,'A111','SCON201','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-18T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00225','SA0064','SI00223','A043','SCON085','SC06','T02','email','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-01-21T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00257','SA0075',NULL,'A049','SCON097','SC06','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-12T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00805','SA0315','SI00804','A146','SCON236','SC03','T01','linkedin','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-10T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00931','SA0361','SI00928','A177','SCON267','SC06','T02','email','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-03-01T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00896','SA0346','SI00895','A172','SCON262','SC06','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-01-21T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00471','SA0163',NULL,'A085','SCON169','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-04-09T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00573','SA0210','SI00572','A102','SCON192','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-02T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00413','SA0136','SI00412','A076','SCON151','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-01-24T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00111','SA0031','SI00110','A022','SCON043','SC05','T05','introduction','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-03-16T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00604','SA0225','SI00603','A108','SCON198','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-01-23T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00539','SA0195',NULL,'A097','SCON187','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-01-21T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00279','SA0081','SI00278','A053','SCON105','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-01-26T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00086','SA0024','SI00085','A017','SCON033','SC04','T02','web_inbound','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-03-01T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00791','SA0310','SI00790','A143','SCON233','SC03','T01','linkedin','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-17T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00153','SA0043','SI00152','A030','SCON060','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-21T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00892','SA0344','SI00891','A171','SCON261','SC06','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-04-04T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00813','SA0318','SI00811','A148','SCON238','SC03','T01','linkedin','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-03-22T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00752','SA0295',NULL,'A135','SCON225','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-08T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00580','SA0214',NULL,'A103','SCON193','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-16T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00195','SA0055','SI00193','A038','SCON075','SC01','T02','email','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-13T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00010','SA0003','SI00008','A002','SCON003','SC05','T05','introduction','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-01-28T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00566','SA0207',NULL,'A101','SCON191','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-23T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00135','SA0037','SI00133','A027','SCON053','SC03','T01','linkedin','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-03-04T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00199','SA0056','SI00198','A039','SCON077','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-19T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00901','SA0347','SI00900','A172','SCON262','SC06','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-01-26T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00298','SA0088',NULL,'A057','SCON113','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-23T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00378','SA0120','SI00377','A070','SCON139','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-10T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00339','SA0103',NULL,'A064','SCON127','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-31T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00581','SA0214','SI00580','A103','SCON193','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-16T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00918','SA0356',NULL,'A175','SCON265','SC06','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-16T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00109','SA0030','SI00106','A021','SCON041','SC02','T01','introduction','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-03-15T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00154','SA0043','SI00152','A030','SCON060','SC03','T01','linkedin','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-02-23T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00810','SA0317','SI00808','A147','SCON237','SC03','T01','linkedin','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-03-15T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00119','SA0033','SI00118','A024','SCON047','SC02','T01','introduction','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-25T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00152','SA0043',NULL,'A030','SCON060','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-21T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00353','SA0108','SI00351','A066','SCON131','SC01','T02','email','replied','not_interested','Contact declined and requested no more messages to this contact.','2025-02-01T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00547','SA0199',NULL,'A098','SCON188','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-02T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00938','SA0364','SI00937','A178','SCON268','SC06','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-16T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00751','SA0294','SI00750','A135','SCON225','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-03T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00676','SA0258','SI00673','A121','SCON211','SC01','T02','email','opt_out','do_not_contact','Opt-out applies to this contact, not automatically to all people at the brand.','2025-02-11T11:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00717','SA0278','SI00716','A129','SCON219','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-01-20T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00128','SA0036',NULL,'A026','SCON051','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-23T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00469','SA0162',NULL,'A085','SCON169','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-04-02T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00799','SA0313',NULL,'A145','SCON235','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-26T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00528','SA0190',NULL,'A094','SCON184','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-28T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00513','SA0182','SI00512','A092','SCON182','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-02T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00228','SA0066',NULL,'A044','SCON087','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-01-29T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00072','SA0020','SI00071','A014','SCON027','SC04','T02','web_inbound','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-20T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00864','SA0334','SI00861','A162','SCON252','SC05','T05','introduction','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-01-31T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00416','SA0138',NULL,'A076','SCON151','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-05T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00259','SA0076',NULL,'A050','SCON099','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-07T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00354','SA0108','SI00351','A066','SCON131','SC01','T02','email','opt_out','do_not_contact','Opt-out applies to this contact, not automatically to all people at the brand.','2025-02-01T11:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00835','SA0326',NULL,'A154','SCON244','SC04','T02','web_inbound','web_inbound','interest_submitted','Initial sponsorship conversation recorded for this contact.','2025-02-14T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00272','SA0079','SI00268','A051','SCON101','SC03','T01','linkedin','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-03-17T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00371','SA0117',NULL,'A069','SCON137','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-03T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00021','SA0006','SI00019','A003','SCON006','SC03','T01','linkedin','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-03-28T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00439','SA0147','SI00437','A080','SCON160','SC01','T02','email','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-02-27T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00367','SA0115',NULL,'A069','SCON137','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-19T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00084','SA0023','SI00081','A016','SCON031','SC05','T05','introduction','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-02-28T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00223','SA0064',NULL,'A043','SCON085','SC06','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-01-20T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00412','SA0136',NULL,'A076','SCON151','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-01-24T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00263','SA0077','SI00262','A050','SCON100','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-11T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00122','SA0034',NULL,'A025','SCON049','SC05','T05','introduction','introduction_received','introduced','Initial sponsorship conversation recorded for this contact.','2025-03-03T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00944','SA0367','SI00943','A179','SCON269','SC06','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-23T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00112','SA0031','SI00110','A022','SCON043','SC05','T05','introduction','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-03-17T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00733','SA0286','SI00732','A131','SCON221','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-15T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00234','SA0068','SI00232','A045','SCON089','SC03','T01','linkedin','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-02-01T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00716','SA0278',NULL,'A129','SCON219','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-01-20T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00222','SA0063','SI00218','A042','SCON083','SC03','T01','linkedin','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-03-15T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00541','SA0196',NULL,'A097','SCON187','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-01-26T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00455','SA0155',NULL,'A083','SCON165','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-14T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00726','SA0283',NULL,'A130','SCON220','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-08T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00140','SA0038','SI00138','A028','SCON055','SC06','T02','email','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-04T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00620','SA0232','SI00619','A111','SCON201','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-13T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00070','SA0019','SI00067','A013','SCON025','SC05','T05','introduction','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-02-19T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00801','SA0313','SI00799','A145','SCON235','SC03','T01','linkedin','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-03-01T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00550','SA0200','SI00549','A098','SCON188','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-09T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00310','SA0092','SI00309','A059','SCON117','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-24T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00760','SA0298','SI00759','A137','SCON227','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-17T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00641','SA0242','SI00640','A115','SCON205','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-13T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00274','SA0080','SI00273','A052','SCON103','SC06','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-01-20T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00432','SA0145',NULL,'A079','SCON157','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-26T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00915','SA0354','SI00914','A174','SCON264','SC06','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-16T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00673','SA0258',NULL,'A121','SCON211','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-08T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00183','SA0053',NULL,'A036','SCON071','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-01-29T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00721','SA0280','SI00720','A129','SCON219','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-01T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00158','SA0045',NULL,'A031','SCON061','SC06','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-24T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00661','SA0252','SI00660','A118','SCON208','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-01-25T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00179','SA0051','SI00177','A035','SCON069','SC01','T02','email','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-01-23T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00648','SA0246',NULL,'A116','SCON206','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-25T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00808','SA0317',NULL,'A147','SCON237','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-12T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00949','SA0370',NULL,'A180','SCON270','SC06','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-30T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00727','SA0283','SI00726','A130','SCON220','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-08T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00099','SA0027','SI00097','A020','SCON039','SC04','T02','web_inbound','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-03-11T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00342','SA0104',NULL,'A065','SCON129','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-01-22T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00600','SA0223','SI00599','A107','SCON197','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-04-06T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00479','SA0166','SI00478','A086','SCON171','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-01-25T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00202','SA0058',NULL,'A039','SCON077','SC03','T01','linkedin','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-03T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00175','SA0050',NULL,'A034','SCON067','SC06','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-01T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00287','SA0085',NULL,'A055','SCON109','SC06','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-09T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00237','SA0069','SI00235','A045','SCON090','SC03','T01','linkedin','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-02-06T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00464','SA0159','SI00463','A084','SCON167','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-26T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00622','SA0233','SI00621','A111','SCON201','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-18T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00592','SA0219','SI00591','A106','SCON196','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-25T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00363','SA0113',NULL,'A068','SCON135','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-17T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00663','SA0253','SI00662','A118','SCON208','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-01T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00080','SA0022','SI00079','A015','SCON030','SC02','T01','introduction','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-28T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00785','SA0308',NULL,'A142','SCON232','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-05T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00319','SA0096','SI00318','A060','SCON120','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-08T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00125','SA0034','SI00122','A025','SCON049','SC05','T05','introduction','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-03-06T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00069','SA0019','SI00067','A013','SCON025','SC05','T05','introduction','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-02-18T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00309','SA0092',NULL,'A059','SCON117','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-24T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00201','SA0057','SI00200','A039','SCON077','SC03','T01','linkedin','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-24T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00675','SA0258','SI00673','A121','SCON211','SC01','T02','email','replied','not_interested','Contact declined and requested no more messages to this contact.','2025-02-11T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00262','SA0077',NULL,'A050','SCON100','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-11T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00410','SA0135','SI00409','A075','SCON150','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-01-24T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00382','SA0122',NULL,'A071','SCON141','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-05T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00066','SA0018','SI00063','A012','SCON023','SC02','T01','introduction','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-02-16T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00646','SA0245',NULL,'A116','SCON206','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-20T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00103','SA0029',NULL,'A020','SCON040','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-21T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00408','SA0134','SI00407','A075','SCON149','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-01T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00608','SA0227','SI00607','A108','SCON198','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-04T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00067','SA0019',NULL,'A013','SCON025','SC05','T05','introduction','introduction_received','introduced','Initial sponsorship conversation recorded for this contact.','2025-02-16T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00403','SA0132',NULL,'A075','SCON149','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-01-20T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00160','SA0045','SI00158','A031','SCON061','SC06','T02','email','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-25T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00200','SA0057',NULL,'A039','SCON077','SC03','T01','linkedin','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-24T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00377','SA0120',NULL,'A070','SCON139','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-10T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00453','SA0154',NULL,'A082','SCON163','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-19T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00570','SA0209',NULL,'A102','SCON192','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-25T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00761','SA0299',NULL,'A137','SCON227','SC03','T01','linkedin','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-22T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00653','SA0248','SI00652','A117','SCON207','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-27T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00827','SA0323','SI00825','A151','SCON241','SC04','T02','web_inbound','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-01-28T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00039','SA0011','SI00038','A007','SCON013','SC05','T05','introduction','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-01-30T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00090','SA0025','SI00089','A018','SCON035','SC02','T01','introduction','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-03-04T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00804','SA0315',NULL,'A146','SCON236','SC03','T01','linkedin','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-10T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00506','SA0179',NULL,'A091','SCON181','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-23T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00882','SA0340','SI00881','A168','SCON258','SC05','T05','introduction','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-03-12T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00063','SA0018',NULL,'A012','SCON023','SC02','T01','introduction','introduction_received','introduced','Initial sponsorship conversation recorded for this contact.','2025-02-13T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00061','SA0017','SI00059','A011','SCON021','SC04','T02','web_inbound','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-02-12T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00638','SA0241',NULL,'A114','SCON204','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-18T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00544','SA0197','SI00543','A097','SCON187','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-02T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00390','SA0125','SI00388','A072','SCON143','SC01','T02','email','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-03-15T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00782','SA0307',NULL,'A141','SCON231','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-01-29T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00338','SA0102','SI00336','A063','SCON126','SC03','T01','linkedin','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-04-07T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00307','SA0091',NULL,'A058','SCON115','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-01T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00824','SA0322','SI00820','A150','SCON240','SC03','T01','linkedin','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-01-25T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00941','SA0366',NULL,'A179','SCON269','SC06','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-16T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00303','SA0089',NULL,'A058','SCON115','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-17T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00315','SA0095',NULL,'A060','SCON119','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-03T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00549','SA0200',NULL,'A098','SCON188','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-09T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00077','SA0021','SI00075','A015','SCON029','SC02','T01','introduction','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-02-24T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00406','SA0133','SI00405','A075','SCON149','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-01-25T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00619','SA0232',NULL,'A111','SCON201','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-13T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00235','SA0069',NULL,'A045','SCON090','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-04T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00697','SA0269',NULL,'A125','SCON215','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-13T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00220','SA0063','SI00218','A042','SCON083','SC03','T01','linkedin','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-03-13T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00483','SA0168','SI00482','A087','SCON173','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-01-26T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00285','SA0084',NULL,'A054','SCON107','SC03','T01','linkedin','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-14T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00129','SA0036','SI00128','A026','SCON051','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-23T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00515','SA0183','SI00514','A092','SCON182','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-07T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00092','SA0025','SI00089','A018','SCON035','SC02','T01','introduction','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-03-06T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00295','SA0087','SI00293','A056','SCON111','SC01','T02','email','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-17T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00146','SA0040','SI00145','A029','SCON057','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-15T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00862','SA0334','SI00861','A162','SCON252','SC05','T05','introduction','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-01-29T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00737','SA0287','SI00734','A132','SCON222','SC01','T02','email','opt_out','do_not_contact','Opt-out applies to this contact, not automatically to all people at the brand.','2025-02-13T11:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00157','SA0044','SI00155','A030','SCON060','SC01','T02','email','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-03-03T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00767','SA0301','SI00765','A138','SCON228','SC03','T01','linkedin','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-03-27T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00216','SA0062','SI00213','A041','SCON081','SC01','T02','email','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-03-07T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00685','SA0263',NULL,'A123','SCON213','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-27T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00097','SA0027',NULL,'A020','SCON039','SC04','T02','web_inbound','web_inbound','interest_submitted','Initial sponsorship conversation recorded for this contact.','2025-03-09T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00881','SA0340',NULL,'A168','SCON258','SC05','T05','introduction','introduction_received','introduced','Initial sponsorship conversation recorded for this contact.','2025-03-09T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00532','SA0192',NULL,'A095','SCON185','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-28T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00768','SA0301','SI00765','A138','SCON228','SC03','T01','linkedin','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-03-28T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00251','SA0072','SI00248','A048','SCON095','SC03','T01','linkedin','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-02-23T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00046','SA0013',NULL,'A009','SCON017','SC02','T01','introduction','introduction_received','introduced','Initial sponsorship conversation recorded for this contact.','2025-02-04T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00644','SA0244',NULL,'A115','SCON205','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-25T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00396','SA0128','SI00395','A073','SCON145','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-31T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00680','SA0260','SI00679','A122','SCON212','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-20T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00461','SA0158',NULL,'A084','SCON167','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-21T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00231','SA0067','SI00230','A044','SCON087','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-05T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00678','SA0259','SI00677','A122','SCON212','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-15T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00794','SA0312',NULL,'A144','SCON234','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-19T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00267','SA0078','SI00265','A050','SCON100','SC03','T01','linkedin','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-03-21T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00625','SA0235',NULL,'A112','SCON202','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-20T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00538','SA0194','SI00536','A096','SCON186','SC01','T02','email','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-04-02T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00557','SA0203',NULL,'A100','SCON190','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-16T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00916','SA0355',NULL,'A175','SCON265','SC06','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-11T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00906','SA0350',NULL,'A173','SCON263','SC06','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-02T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00890','SA0343','SI00889','A171','SCON261','SC06','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-30T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00446','SA0150','SI00445','A081','SCON161','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-05T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00356','SA0109','SI00355','A067','SCON133','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-05T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00007','SA0002','SI00005','A001','SCON002','SC03','T01','linkedin','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-03-17T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00526','SA0189',NULL,'A094','SCON184','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-21T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00659','SA0251','SI00658','A118','SCON208','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-01-20T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00863','SA0334','SI00861','A162','SCON252','SC05','T05','introduction','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-01-30T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00533','SA0192','SI00532','A095','SCON185','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-28T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00666','SA0255',NULL,'A119','SCON209','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-01-30T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00419','SA0139','SI00418','A077','SCON153','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-01-31T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00662','SA0253',NULL,'A118','SCON208','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-01T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00523','SA0187','SI00522','A093','SCON183','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-21T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00012','SA0004',NULL,'A002','SCON004','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-07T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00022','SA0007',NULL,'A004','SCON007','SC02','T01','introduction','introduction_received','introduced','Initial sponsorship conversation recorded for this contact.','2025-01-30T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00535','SA0193','SI00534','A095','SCON185','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-04-04T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00136','SA0037','SI00133','A027','SCON053','SC03','T01','linkedin','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-03-05T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00828','SA0323','SI00825','A151','SCON241','SC04','T02','web_inbound','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-01-29T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00857','SA0333',NULL,'A161','SCON251','SC05','T05','introduction','introduction_received','introduced','Initial sponsorship conversation recorded for this contact.','2025-01-20T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00889','SA0343',NULL,'A171','SCON261','SC06','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-30T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00313','SA0094',NULL,'A059','SCON117','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-08T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00148','SA0041','SI00147','A029','SCON057','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-22T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00383','SA0122','SI00382','A071','SCON141','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-05T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00693','SA0267',NULL,'A124','SCON214','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-13T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00587','SA0217',NULL,'A105','SCON195','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-23T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00280','SA0081','SI00278','A053','SCON105','SC01','T02','email','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-01-27T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00766','SA0301','SI00765','A138','SCON228','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-24T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00829','SA0324',NULL,'A152','SCON242','SC04','T02','web_inbound','web_inbound','interest_submitted','Initial sponsorship conversation recorded for this contact.','2025-01-31T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00206','SA0059','SI00204','A040','SCON079','SC06','T02','email','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-02-27T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00451','SA0153',NULL,'A082','SCON163','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-12T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00739','SA0288','SI00738','A133','SCON223','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-17T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00385','SA0123','SI00384','A071','SCON141','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-10T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00507','SA0179','SI00506','A091','SCON181','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-23T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00554','SA0201','SI00551','A099','SCON189','SC01','T02','email','opt_out','do_not_contact','Opt-out applies to this contact, not automatically to all people at the brand.','2025-02-07T11:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00898','SA0346','SI00895','A172','SCON262','SC06','T02','email','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-02-12T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00028','SA0008','SI00026','A005','SCON009','SC03','T01','linkedin','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-10T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00607','SA0227',NULL,'A108','SCON198','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-04T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00559','SA0204',NULL,'A100','SCON190','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-23T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00845','SA0329','SI00843','A157','SCON247','SC04','T02','web_inbound','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-03-11T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00720','SA0280',NULL,'A129','SCON219','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-01T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00920','SA0357',NULL,'A175','SCON265','SC06','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-23T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00623','SA0234',NULL,'A111','SCON201','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-25T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00428','SA0143',NULL,'A079','SCON157','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-14T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00467','SA0161',NULL,'A085','SCON169','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-28T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00947','SA0369',NULL,'A180','SCON270','SC06','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-23T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00306','SA0090','SI00305','A058','SCON115','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-22T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00491','SA0172',NULL,'A089','SCON177','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-09T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00763','SA0300',NULL,'A137','SCON227','SC03','T01','linkedin','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-29T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00933','SA0362',NULL,'A178','SCON268','SC06','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-04T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00172','SA0048','SI00171','A034','SCON067','SC06','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-01-20T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00283','SA0083',NULL,'A054','SCON107','SC03','T01','linkedin','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-07T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00079','SA0022',NULL,'A015','SCON030','SC02','T01','introduction','introduction_received','introduced','Initial sponsorship conversation recorded for this contact.','2025-02-26T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00879','SA0339','SI00877','A167','SCON257','SC05','T05','introduction','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-03-06T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00240','SA0070','SI00238','A046','SCON091','SC06','T02','email','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-08T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00602','SA0224','SI00601','A107','SCON197','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-04-13T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00308','SA0091','SI00307','A058','SCON115','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-01T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00351','SA0108',NULL,'A066','SCON131','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-01-29T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00759','SA0298',NULL,'A137','SCON227','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-17T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00034','SA0010',NULL,'A006','SCON011','SC05','T05','introduction','introduction_received','introduced','Initial sponsorship conversation recorded for this contact.','2025-02-14T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00907','SA0350','SI00906','A173','SCON263','SC06','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-02T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00478','SA0166',NULL,'A086','SCON171','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-01-25T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00091','SA0025','SI00089','A018','SCON035','SC02','T01','introduction','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-03-05T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00633','SA0238','SI00632','A113','SCON203','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-11T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00166','SA0046','SI00163','A032','SCON063','SC01','T02','email','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-03-05T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00700','SA0270','SI00699','A125','SCON215','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-20T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00926','SA0360',NULL,'A176','SCON266','SC06','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-02T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00203','SA0058','SI00202','A039','SCON077','SC03','T01','linkedin','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-03T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00144','SA0039','SI00143','A029','SCON057','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-10T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00009','SA0003','SI00008','A002','SCON003','SC05','T05','introduction','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-01-27T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00096','SA0026','SI00093','A019','SCON037','SC05','T05','introduction','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-03-09T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00577','SA0212','SI00576','A103','SCON193','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-04T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00142','SA0038','SI00138','A028','SCON055','SC06','T02','email','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-02-06T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00033','SA0009','SI00031','A005','SCON010','SC03','T01','linkedin','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-15T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00769','SA0301','SI00765','A138','SCON228','SC03','T01','linkedin','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-03-29T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00344','SA0105',NULL,'A065','SCON129','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-01-27T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00682','SA0261','SI00681','A122','SCON212','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-27T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00504','SA0178','SI00503','A090','SCON180','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-20T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00321','SA0096','SI00318','A060','SCON120','SC01','T02','email','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-03-10T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00057','SA0016','SI00056','A010','SCON020','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-19T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00495','SA0174',NULL,'A089','SCON177','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-21T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00509','SA0180','SI00508','A091','SCON181','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-28T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00595','SA0221',NULL,'A106','SCON196','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-04-06T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00437','SA0147',NULL,'A080','SCON160','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-25T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00632','SA0238',NULL,'A113','SCON203','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-11T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00015','SA0005',NULL,'A003','SCON005','SC04','T02','web_inbound','web_inbound','interest_submitted','Initial sponsorship conversation recorded for this contact.','2025-03-14T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00051','SA0014','SI00050','A010','SCON019','SC05','T05','introduction','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-08T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00639','SA0241','SI00638','A114','SCON204','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-18T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00268','SA0079',NULL,'A051','SCON101','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-14T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00434','SA0146',NULL,'A080','SCON159','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-21T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00574','SA0211',NULL,'A102','SCON192','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-09T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00910','SA0352',NULL,'A174','SCON264','SC06','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-04T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00207','SA0060',NULL,'A040','SCON080','SC06','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-02T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00269','SA0079','SI00268','A051','SCON101','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-14T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00304','SA0089','SI00303','A058','SCON115','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-17T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00815','SA0319','SI00814','A149','SCON239','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-26T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00424','SA0141',NULL,'A078','SCON155','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-12T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00869','SA0336',NULL,'A164','SCON254','SC05','T05','introduction','introduction_received','introduced','Initial sponsorship conversation recorded for this contact.','2025-02-09T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00143','SA0039',NULL,'A029','SCON057','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-10T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00438','SA0147','SI00437','A080','SCON160','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-25T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00433','SA0145','SI00432','A079','SCON157','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-26T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00150','SA0042','SI00149','A030','SCON059','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-17T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00537','SA0194','SI00536','A096','SCON186','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-30T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00180','SA0052',NULL,'A035','SCON070','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-01-26T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00126','SA0035',NULL,'A025','SCON050','SC05','T05','introduction','introduction_received','introduced','Initial sponsorship conversation recorded for this contact.','2025-03-07T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00731','SA0285','SI00730','A131','SCON221','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-08T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00940','SA0365','SI00939','A179','SCON269','SC06','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-11T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00681','SA0261',NULL,'A122','SCON212','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-27T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00174','SA0049','SI00173','A034','SCON067','SC06','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-01-25T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00238','SA0070',NULL,'A046','SCON091','SC06','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-07T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00291','SA0086','SI00290','A055','SCON110','SC06','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-13T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00788','SA0309',NULL,'A143','SCON233','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-12T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00460','SA0157','SI00459','A083','SCON165','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-26T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00035','SA0010','SI00034','A006','SCON011','SC05','T05','introduction','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-15T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00186','SA0053','SI00183','A036','SCON071','SC03','T01','linkedin','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-01-31T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00293','SA0087',NULL,'A056','SCON111','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-16T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00705','SA0273',NULL,'A126','SCON216','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-27T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00855','SA0332',NULL,'A160','SCON250','SC04','T02','web_inbound','web_inbound','interest_submitted','Initial sponsorship conversation recorded for this contact.','2025-03-28T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00496','SA0174','SI00495','A089','SCON177','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-21T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00176','SA0050','SI00175','A034','SCON067','SC06','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-01T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00501','SA0177',NULL,'A090','SCON179','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-28T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00182','SA0052','SI00180','A035','SCON070','SC01','T02','email','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-01-28T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00108','SA0030','SI00106','A021','SCON041','SC02','T01','introduction','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-03-14T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00048','SA0013','SI00046','A009','SCON017','SC02','T01','introduction','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-02-06T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00690','SA0265','SI00689','A124','SCON214','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-01T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00756','SA0297',NULL,'A136','SCON226','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-10T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00466','SA0160','SI00465','A084','SCON167','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-04-02T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00026','SA0008',NULL,'A005','SCON009','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-09T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00575','SA0211','SI00574','A102','SCON192','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-09T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00781','SA0306','SI00779','A140','SCON230','SC01','T02','email','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-02-05T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00702','SA0271','SI00701','A126','SCON216','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-15T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00701','SA0271',NULL,'A126','SCON216','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-15T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00671','SA0257','SI00670','A120','SCON210','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-01T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00546','SA0198','SI00545','A098','SCON188','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-01-28T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00233','SA0068','SI00232','A045','SCON089','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-01-31T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00603','SA0225',NULL,'A108','SCON198','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-01-23T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00628','SA0236',NULL,'A113','SCON203','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-27T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00134','SA0037','SI00133','A027','SCON053','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-03T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00834','SA0325','SI00831','A153','SCON243','SC04','T02','web_inbound','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-02-12T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00601','SA0224',NULL,'A107','SCON197','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-04-13T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00605','SA0226',NULL,'A108','SCON198','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-01-28T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00897','SA0346','SI00895','A172','SCON262','SC06','T02','email','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-11T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00124','SA0034','SI00122','A025','SCON049','SC05','T05','introduction','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-03-05T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00548','SA0199','SI00547','A098','SCON188','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-02T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00357','SA0110',NULL,'A067','SCON133','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-10T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00654','SA0249',NULL,'A117','SCON207','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-04-01T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00569','SA0208','SI00568','A101','SCON191','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-02T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00840','SA0327','SI00839','A155','SCON245','SC04','T02','web_inbound','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-24T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00943','SA0367',NULL,'A179','SCON269','SC06','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-23T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00440','SA0148',NULL,'A080','SCON160','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-05T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00838','SA0326','SI00835','A154','SCON244','SC04','T02','web_inbound','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-02-19T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00329','SA0098','SI00326','A062','SCON123','SC01','T02','email','opt_out','do_not_contact','Opt-out applies to this contact, not automatically to all people at the brand.','2025-03-20T11:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00540','SA0195','SI00539','A097','SCON187','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-01-21T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00660','SA0252',NULL,'A118','SCON208','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-01-25T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00883','SA0341',NULL,'A169','SCON259','SC05','T05','introduction','introduction_received','introduced','Initial sponsorship conversation recorded for this contact.','2025-03-16T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00297','SA0087','SI00293','A056','SCON111','SC01','T02','email','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-02-19T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00665','SA0254','SI00664','A119','SCON209','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-01-25T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00335','SA0101','SI00334','A063','SCON125','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-04-05T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00773','SA0303',NULL,'A140','SCON230','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-01-22T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00724','SA0282',NULL,'A130','SCON220','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-01T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00790','SA0310',NULL,'A143','SCON233','SC03','T01','linkedin','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-17T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00117','SA0032','SI00114','A023','SCON045','SC04','T02','web_inbound','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-02-20T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00932','SA0361','SI00928','A177','SCON267','SC06','T02','email','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-03-02T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00071','SA0020',NULL,'A014','SCON027','SC04','T02','web_inbound','web_inbound','interest_submitted','Initial sponsorship conversation recorded for this contact.','2025-02-19T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00796','SA0312','SI00794','A144','SCON234','SC03','T01','linkedin','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-22T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00928','SA0361',NULL,'A177','SCON267','SC06','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-25T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00679','SA0260',NULL,'A122','SCON212','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-20T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00797','SA0312','SI00794','A144','SCON234','SC03','T01','linkedin','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-02-23T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00311','SA0093',NULL,'A059','SCON117','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-01T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00115','SA0032','SI00114','A023','SCON045','SC04','T02','web_inbound','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-18T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00476','SA0165',NULL,'A086','SCON171','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-01-20T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00821','SA0322','SI00820','A150','SCON240','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-01-20T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00650','SA0247',NULL,'A116','SCON206','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-04-01T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00364','SA0113','SI00363','A068','SCON135','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-17T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00087','SA0024','SI00085','A017','SCON033','SC04','T02','web_inbound','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-03-02T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00861','SA0334',NULL,'A162','SCON252','SC05','T05','introduction','introduction_received','introduced','Initial sponsorship conversation recorded for this contact.','2025-01-26T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00939','SA0365',NULL,'A179','SCON269','SC06','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-11T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00409','SA0135',NULL,'A075','SCON150','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-01-24T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00655','SA0249','SI00654','A117','SCON207','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-04-01T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00643','SA0243','SI00642','A115','SCON205','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-18T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00037','SA0010','SI00034','A006','SCON011','SC05','T05','introduction','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-02-17T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00296','SA0087','SI00293','A056','SCON111','SC01','T02','email','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-02-18T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00141','SA0038','SI00138','A028','SCON055','SC06','T02','email','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-02-05T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00856','SA0332','SI00855','A160','SCON250','SC04','T02','web_inbound','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-03-31T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00611','SA0229',NULL,'A109','SCON199','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-04T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00886','SA0341','SI00883','A169','SCON259','SC05','T05','introduction','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-03-21T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00521','SA0186','SI00520','A093','SCON183','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-14T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00593','SA0220',NULL,'A106','SCON196','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-30T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00802','SA0314',NULL,'A146','SCON236','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-05T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00699','SA0270',NULL,'A125','SCON215','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-20T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00651','SA0247','SI00650','A116','SCON206','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-04-01T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00498','SA0175','SI00497','A090','SCON179','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-16T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00098','SA0027','SI00097','A020','SCON039','SC04','T02','web_inbound','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-03-10T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00085','SA0024',NULL,'A017','SCON033','SC04','T02','web_inbound','web_inbound','interest_submitted','Initial sponsorship conversation recorded for this contact.','2025-02-28T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00171','SA0048',NULL,'A034','SCON067','SC06','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-01-20T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00803','SA0314','SI00802','A146','SCON236','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-05T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00854','SA0331','SI00851','A159','SCON249','SC04','T02','web_inbound','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-03-26T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00485','SA0169','SI00484','A087','SCON173','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-01-31T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00088','SA0024','SI00085','A017','SCON033','SC04','T02','web_inbound','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-03-03T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00688','SA0264','SI00687','A123','SCON213','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-06T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00914','SA0354',NULL,'A174','SCON264','SC06','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-16T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00945','SA0368',NULL,'A180','SCON270','SC06','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-18T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00147','SA0041',NULL,'A029','SCON057','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-22T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00677','SA0259',NULL,'A122','SCON212','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-15T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00563','SA0205','SI00561','A100','SCON190','SC03','T01','linkedin','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-02-25T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00008','SA0003',NULL,'A002','SCON003','SC05','T05','introduction','introduction_received','introduced','Initial sponsorship conversation recorded for this contact.','2025-01-26T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00922','SA0358',NULL,'A176','SCON266','SC06','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-18T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00792','SA0311',NULL,'A143','SCON233','SC03','T01','linkedin','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-24T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00452','SA0153','SI00451','A082','SCON163','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-12T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00626','SA0235','SI00625','A112','SCON202','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-20T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00210','SA0061',NULL,'A040','SCON080','SC03','T01','linkedin','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-10T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00795','SA0312','SI00794','A144','SCON234','SC03','T01','linkedin','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-19T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00214','SA0062','SI00213','A041','SCON081','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-05T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00851','SA0331',NULL,'A159','SCON249','SC04','T02','web_inbound','web_inbound','interest_submitted','Initial sponsorship conversation recorded for this contact.','2025-03-21T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00426','SA0142',NULL,'A078','SCON155','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-19T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00870','SA0336','SI00869','A164','SCON254','SC05','T05','introduction','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-02-12T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00212','SA0061','SI00210','A040','SCON080','SC03','T01','linkedin','replied','neutral','Contact acknowledged the message without committing to a next step.','2025-03-12T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00843','SA0329',NULL,'A157','SCON247','SC04','T02','web_inbound','web_inbound','interest_submitted','Initial sponsorship conversation recorded for this contact.','2025-03-07T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00430','SA0144',NULL,'A079','SCON157','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-02-19T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00047','SA0013','SI00046','A009','SCON017','SC02','T01','introduction','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-05T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00860','SA0333','SI00857','A161','SCON251','SC05','T05','introduction','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-01-25T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00598','SA0222','SI00597','A107','SCON197','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-04-01T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00806','SA0316',NULL,'A146','SCON236','SC03','T01','linkedin','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-17T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00011','SA0003','SI00008','A002','SCON003','SC05','T05','introduction','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-01-29T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00386','SA0124',NULL,'A071','SCON141','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-17T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00243','SA0071',NULL,'A047','SCON093','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-14T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00582','SA0215',NULL,'A104','SCON194','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-03-11T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00846','SA0329','SI00843','A157','SCON247','SC04','T02','web_inbound','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-03-12T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00894','SA0345','SI00893','A171','SCON261','SC06','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-04-11T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00038','SA0011',NULL,'A007','SCON013','SC05','T05','introduction','introduction_received','introduced','Initial sponsorship conversation recorded for this contact.','2025-01-29T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00322','SA0096','SI00318','A060','SCON120','SC01','T02','email','meeting_held','attended','Discovery conversation took place with the brand contact.','2025-03-11T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00059','SA0017',NULL,'A011','SCON021','SC04','T02','web_inbound','web_inbound','interest_submitted','Initial sponsorship conversation recorded for this contact.','2025-02-10T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00473','SA0164',NULL,'A085','SCON170','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-04-01T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00895','SA0346',NULL,'A172','SCON262','SC06','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-01-21T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00594','SA0220','SI00593','A106','SCON196','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-30T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00288','SA0085','SI00287','A055','SCON109','SC06','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-09T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00290','SA0086',NULL,'A055','SCON110','SC06','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-13T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00722','SA0281',NULL,'A130','SCON220','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-01-27T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00040','SA0011','SI00038','A007','SCON013','SC05','T05','introduction','meeting_booked','scheduled','Sponsor discovery conversation scheduled.','2025-01-31T14:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00347','SA0106','SI00346','A065','SCON129','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-03T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00384','SA0123',NULL,'A071','SCON141','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-10T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00552','SA0201','SI00551','A099','SCON189','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-04T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00370','SA0116','SI00369','A069','SCON137','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-24T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00825','SA0323',NULL,'A151','SCON241','SC04','T02','web_inbound','web_inbound','interest_submitted','Initial sponsorship conversation recorded for this contact.','2025-01-24T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00754','SA0296',NULL,'A135','SCON225','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-15T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00844','SA0329','SI00843','A157','SCON247','SC04','T02','web_inbound','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-03-10T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00317','SA0095','SI00315','A060','SCON119','SC01','T02','email','replied','wrong_contact','Contact said another colleague owns partnership decisions.','2025-03-06T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00368','SA0115','SI00367','A069','SCON137','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-19T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00764','SA0300','SI00763','A137','SCON227','SC03','T01','linkedin','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-29T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00900','SA0347',NULL,'A172','SCON262','SC06','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-01-26T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00435','SA0146','SI00434','A080','SCON159','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-02-21T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00229','SA0066','SI00228','A044','SCON087','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-01-29T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00741','SA0289','SI00740','A133','SCON223','SC01','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-02-22T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00465','SA0160',NULL,'A084','SCON167','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-04-02T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00503','SA0178',NULL,'A090','SCON180','SC01','T02','email','outreach_sent','sent','Initial sponsorship conversation recorded for this contact.','2025-02-20T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00064','SA0018','SI00063','A012','SCON023','SC02','T01','introduction','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-02-14T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00525','SA0188','SI00524','A094','SCON184','SC01','T02','email','delivered','delivered','Outreach delivery confirmed; this is not a response.','2025-03-16T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00865','SA0335',NULL,'A163','SCON253','SC05','T05','introduction','introduction_received','introduced','Initial sponsorship conversation recorded for this contact.','2025-02-02T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00950','SA0370','SI00949','A180','SCON270','SC06','T02','email','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-30T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00817','SA0320','SI00816','A149','SCON239','SC03','T01','linkedin','delivered','delivered','Follow-up outreach delivery confirmed.','2025-03-31T10:05:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00102','SA0028','SI00101','A020','SCON040','SC04','T02','web_inbound','replied','positive','Contact expressed interest in discussing a festival partnership.','2025-03-15T11:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00893','SA0345',NULL,'A171','SCON261','SC06','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-04-11T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00106','SA0030',NULL,'A021','SCON041','SC02','T01','introduction','introduction_received','introduced','Initial sponsorship conversation recorded for this contact.','2025-03-12T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00873','SA0338',NULL,'A166','SCON256','SC05','T05','introduction','introduction_received','introduced','Initial sponsorship conversation recorded for this contact.','2025-02-23T10:00:00+05:30');
INSERT INTO interactions(interaction_id,attempt_id,origin_interaction_id,brand_id,contact_id,sponsor_campaign_id,owner_id,channel,event_type,outcome,summary,occurred_at) VALUES ('SI00395','SA0128',NULL,'A073','SCON145','SC01','T02','email','outreach_sent','sent','Follow-up attempt in the same sponsorship conversation.','2025-03-31T10:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0296','A122','dormant','No contact response recorded after repeated outreach.','SC01','2025-03-17T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0194','A072','engaged','A contact responded; response alone does not establish brand fit.','SC01','2025-03-15T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0396','A165','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC05','2025-02-14T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0008','A003','engaged','A contact responded; response alone does not establish brand fit.','SC04','2025-03-15T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0335','A141','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC03','2025-01-27T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0268','A109','dormant','No contact response recorded after repeated outreach.','SC01','2025-03-01T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0146','A052','qualified','Audience and partnership fit confirmed through the conversation.','SC06','2025-01-21T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0110','A038','qualified','Audience and partnership fit confirmed through the conversation.','SC01','2025-02-13T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0092','A032','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-03-02T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0192','A071','dormant','No contact response recorded after repeated outreach.','SC01','2025-04-04T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0109','A038','engaged','A contact responded; response alone does not establish brand fit.','SC01','2025-02-13T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0044','A015','engaged','A contact responded; response alone does not establish brand fit.','SC02','2025-02-23T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0141','A051','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC03','2025-03-13T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0068','A023','engaged','A contact responded; response alone does not establish brand fit.','SC04','2025-02-18T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0314','A131','dormant','No contact response recorded after repeated outreach.','SC01','2025-03-05T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0118','A042','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC03','2025-03-11T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0140','A050','engaged','A contact responded; response alone does not establish brand fit.','SC01','2025-03-08T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0402','A167','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC05','2025-02-28T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0282','A115','dormant','No contact response recorded after repeated outreach.','SC01','2025-04-12T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0357','A150','qualified','Audience and partnership fit confirmed through the conversation.','SC03','2025-01-23T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0143','A051','qualified','Audience and partnership fit confirmed through the conversation.','SC03','2025-03-15T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0081','A027','qualified','Audience and partnership fit confirmed through the conversation.','SC03','2025-03-04T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0378','A158','engaged','A contact responded; response alone does not establish brand fit.','SC04','2025-03-17T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0019','A007','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC05','2025-01-28T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0324','A136','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC03','2025-03-08T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0255','A102','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-02-23T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0150','A054','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC03','2025-01-18T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0124','A044','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-01-23T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0038','A013','engaged','A contact responded; response alone does not establish brand fit.','SC05','2025-02-17T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0423','A176','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC06','2025-02-16T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0265','A108','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-01-21T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0367','A154','engaged','A contact responded; response alone does not establish brand fit.','SC04','2025-02-17T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0276','A112','unqualified','Contact interest exists, but the brand does not match the partnership brief.','SC01','2025-02-23T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0232','A091','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-02-21T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0022','A008','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC04','2025-01-31T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0067','A023','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC04','2025-01-26T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0286','A118','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-01-16T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0166','A060','qualified','Correct decision maker confirmed partnership fit after a colleague redirected the conversation.','SC01','2025-03-09T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0059','A020','engaged','A contact responded; response alone does not establish brand fit.','SC04','2025-03-10T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0152','A055','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC06','2025-01-25T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0034','A012','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC02','2025-01-24T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0105','A037','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC06','2025-02-04T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0078','A026','qualified','Audience and partnership fit confirmed through the conversation.','SC01','2025-02-24T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0179','A065','engaged','A second contact at the brand responded; the original person has not replied.','SC01','2025-01-28T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0056','A019','engaged','A contact responded; response alone does not establish brand fit.','SC05','2025-03-07T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0217','A083','dormant','No contact response recorded after repeated outreach.','SC01','2025-04-13T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0257','A103','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-03-02T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0095','A033','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC03','2025-01-21T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0370','A155','engaged','A contact responded; response alone does not establish brand fit.','SC04','2025-02-24T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0290','A120','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-01-30T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0297','A123','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-02-20T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0047','A016','engaged','A contact responded; response alone does not establish brand fit.','SC05','2025-02-26T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0117','A041','qualified','Audience and partnership fit confirmed through the conversation.','SC01','2025-03-06T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0007','A003','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC04','2025-01-15T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0106','A037','engaged','A contact responded; response alone does not establish brand fit.','SC06','2025-02-06T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0114','A040','engaged','A contact responded; response alone does not establish brand fit.','SC06','2025-02-27T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0065','A022','engaged','A contact responded; response alone does not establish brand fit.','SC05','2025-03-16T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0331','A139','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC03','2025-03-29T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0030','A010','qualified','Audience and partnership fit confirmed through the conversation.','SC05','2025-02-08T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0422','A175','dormant','No contact response recorded after repeated outreach.','SC06','2025-03-13T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0385','A161','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC05','2025-01-17T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0198','A075','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-01-15T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0207','A079','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-02-12T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0271','A110','unqualified','No viable sponsorship discussion is open after the response.','SC01','2025-02-09T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0348','A146','dormant','No contact response recorded after repeated outreach.','SC03','2025-04-04T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0003','A001','qualified','Audience and partnership fit confirmed through the conversation.','SC02','2025-03-04T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0240','A095','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-03-21T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0326','A137','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC03','2025-03-15T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0375','A157','engaged','A contact responded; response alone does not establish brand fit.','SC04','2025-03-10T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0365','A153','qualified','Audience and partnership fit confirmed through the conversation.','SC04','2025-02-10T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0159','A057','qualified','Audience and partnership fit confirmed through the conversation.','SC03','2025-02-24T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0338','A142','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC03','2025-02-03T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0128','A046','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC06','2025-02-06T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0186','A068','dormant','No contact response recorded after repeated outreach.','SC01','2025-03-14T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0122','A043','engaged','A contact responded; response alone does not establish brand fit.','SC06','2025-01-21T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0406','A168','engaged','A contact responded; response alone does not establish brand fit.','SC05','2025-03-12T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0424','A176','dormant','No contact response recorded after repeated outreach.','SC06','2025-03-20T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0111','A039','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC03','2025-02-18T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0021','A007','qualified','Audience and partnership fit confirmed through the conversation.','SC05','2025-01-30T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0010','A004','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC02','2025-01-15T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0072','A024','qualified','Audience and partnership fit confirmed through the conversation.','SC02','2025-02-25T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0325','A136','engaged','A contact responded; response alone does not establish brand fit.','SC03','2025-03-13T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0230','A090','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-02-14T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0102','A036','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC03','2025-01-28T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0421','A175','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC06','2025-02-09T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0237','A093','dormant','No contact response recorded after repeated outreach.','SC01','2025-04-08T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0091','A031','qualified','Audience and partnership fit confirmed through the conversation.','SC06','2025-02-25T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0225','A087','dormant','No contact response recorded after repeated outreach.','SC01','2025-02-25T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0405','A168','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC05','2025-03-07T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0246','A098','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-01-26T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0229','A089','dormant','No contact response recorded after repeated outreach.','SC01','2025-03-11T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0360','A151','qualified','Audience and partnership fit confirmed through the conversation.','SC04','2025-01-27T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0413','A171','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC06','2025-03-28T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0371','A155','unqualified','Contact interest exists, but the brand does not match the partnership brief.','SC04','2025-02-24T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0299','A124','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-02-27T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0134','A048','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC03','2025-02-20T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0317','A132','unqualified','No viable sponsorship discussion is open after the response.','SC01','2025-02-13T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0048','A016','qualified','Audience and partnership fit confirmed through the conversation.','SC05','2025-02-26T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0414','A172','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC06','2025-01-19T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0218','A084','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-03-19T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0394','A164','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC05','2025-02-07T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0420','A174','dormant','No contact response recorded after repeated outreach.','SC06','2025-03-06T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0041','A014','engaged','A contact responded; response alone does not establish brand fit.','SC04','2025-02-20T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0062','A021','engaged','A contact responded; response alone does not establish brand fit.','SC02','2025-03-13T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0368','A154','qualified','Audience and partnership fit confirmed through the conversation.','SC04','2025-02-17T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0403','A167','engaged','A contact responded; response alone does not establish brand fit.','SC05','2025-03-05T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0332','A139','engaged','A contact responded; response alone does not establish brand fit.','SC03','2025-04-03T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0024','A008','qualified','Audience and partnership fit confirmed through the conversation.','SC04','2025-02-02T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0070','A024','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC02','2025-02-02T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0407','A169','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC05','2025-03-14T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0082','A028','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC06','2025-02-02T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0280','A114','dormant','No contact response recorded after repeated outreach.','SC01','2025-04-05T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0253','A101','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-02-16T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0196','A073','dormant','No contact response recorded after repeated outreach.','SC01','2025-04-18T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0346','A145','engaged','A contact responded; response alone does not establish brand fit.','SC03','2025-03-01T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0025','A009','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC02','2025-02-03T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0256','A102','dormant','No contact response recorded after repeated outreach.','SC01','2025-03-27T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0427','A177','qualified','Audience and partnership fit confirmed through the conversation.','SC06','2025-02-28T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0210','A080','engaged','A contact responded; response alone does not establish brand fit.','SC01','2025-02-24T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0322','A135','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-03-01T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0398','A165','unqualified','Contact interest exists, but the brand does not match the partnership brief.','SC05','2025-02-19T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0301','A125','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-03-06T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0115','A041','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-03-04T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0191','A071','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-03-03T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0130','A046','qualified','Audience and partnership fit confirmed through the conversation.','SC06','2025-02-08T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0032','A011','engaged','A contact responded; response alone does not establish brand fit.','SC04','2025-02-11T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0303','A126','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-03-13T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0377','A158','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC04','2025-03-12T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0433','A180','dormant','No contact response recorded after repeated outreach.','SC06','2025-04-17T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0379','A158','qualified','Audience and partnership fit confirmed through the conversation.','SC04','2025-03-17T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0173','A063','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-03-22T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0337','A141','unqualified','Contact interest exists, but the brand does not match the partnership brief.','SC03','2025-02-01T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0201','A076','dormant','No contact response recorded after repeated outreach.','SC01','2025-02-23T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0315','A132','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-02-08T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0154','A056','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-02-01T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0219','A084','dormant','No contact response recorded after repeated outreach.','SC01','2025-04-20T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0107','A037','qualified','Audience and partnership fit confirmed through the conversation.','SC06','2025-02-06T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0018','A006','qualified','Audience and partnership fit confirmed through the conversation.','SC05','2025-02-15T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0142','A051','engaged','A contact responded; response alone does not establish brand fit.','SC03','2025-03-15T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0108','A038','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-02-11T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0221','A085','engaged','A second contact at the brand responded; the original person has not replied.','SC01','2025-04-03T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0376','A157','qualified','Audience and partnership fit confirmed through the conversation.','SC04','2025-03-10T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0039','A013','qualified','Audience and partnership fit confirmed through the conversation.','SC05','2025-02-17T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0085','A029','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-02-09T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0429','A178','dormant','No contact response recorded after repeated outreach.','SC06','2025-04-03T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0273','A111','dormant','No contact response recorded after repeated outreach.','SC01','2025-03-15T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0100','A035','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-01-21T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0116','A041','engaged','A contact responded; response alone does not establish brand fit.','SC01','2025-03-06T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0260','A104','engaged','A contact responded; response alone does not establish brand fit.','SC01','2025-03-14T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0014','A005','engaged','A contact responded; response alone does not establish brand fit.','SC03','2025-02-10T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0418','A173','dormant','No contact response recorded after repeated outreach.','SC06','2025-02-27T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0123','A043','unqualified','Contact interest exists, but the brand does not match the partnership brief.','SC06','2025-01-21T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0208','A079','dormant','No contact response recorded after repeated outreach.','SC01','2025-03-16T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0001','A001','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC02','2025-03-03T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0328','A138','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC03','2025-03-22T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0089','A031','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC06','2025-02-23T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0263','A106','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-03-23T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0294','A121','unqualified','No viable sponsorship discussion is open after the response.','SC01','2025-02-11T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0098','A034','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC06','2025-01-19T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0046','A016','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC05','2025-02-21T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0189','A070','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-02-24T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0042','A014','qualified','Audience and partnership fit confirmed through the conversation.','SC04','2025-02-20T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0043','A015','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC02','2025-02-14T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0094','A032','qualified','Audience and partnership fit confirmed through the conversation.','SC01','2025-03-04T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0355','A150','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC03','2025-01-15T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0180','A066','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-01-27T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0349','A147','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC03','2025-03-10T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0373','A156','engaged','A contact responded; response alone does not establish brand fit.','SC04','2025-03-03T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0431','A179','dormant','No contact response recorded after repeated outreach.','SC06','2025-04-10T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0307','A128','engaged','A contact responded; response alone does not establish brand fit.','SC01','2025-04-01T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0020','A007','engaged','A contact responded; response alone does not establish brand fit.','SC05','2025-01-30T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0340','A143','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC03','2025-02-10T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0223','A086','dormant','No contact response recorded after repeated outreach.','SC01','2025-02-19T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0049','A017','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC04','2025-02-27T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0292','A121','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-02-06T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0147','A053','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-01-25T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0012','A004','qualified','Audience and partnership fit confirmed through the conversation.','SC02','2025-01-31T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0309','A129','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-01-18T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0206','A078','dormant','No contact response recorded after repeated outreach.','SC01','2025-03-09T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0353','A148','engaged','A contact responded; response alone does not establish brand fit.','SC03','2025-03-22T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0363','A153','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC04','2025-02-05T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0212','A081','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-02-26T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0026','A009','engaged','A contact responded; response alone does not establish brand fit.','SC02','2025-02-05T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0066','A022','qualified','Audience and partnership fit confirmed through the conversation.','SC05','2025-03-16T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0058','A020','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC04','2025-03-08T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0244','A097','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-01-19T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0176','A064','engaged','A contact responded; response alone does not establish brand fit.','SC01','2025-04-03T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0126','A045','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC03','2025-01-30T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0389','A162','engaged','A contact responded; response alone does not establish brand fit.','SC05','2025-01-29T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0005','A002','engaged','A contact responded; response alone does not establish brand fit.','SC05','2025-01-27T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0204','A077','unqualified','No viable sponsorship discussion is open after the response.','SC01','2025-02-03T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0400','A166','engaged','A contact responded; response alone does not establish brand fit.','SC05','2025-02-26T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0416','A172','qualified','Audience and partnership fit confirmed through the conversation.','SC06','2025-02-11T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0040','A014','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC04','2025-02-07T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0121','A043','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC06','2025-01-16T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0195','A073','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-03-17T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0170','A062','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-03-15T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0113','A040','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC06','2025-02-25T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0169','A061','unqualified','Contact interest exists, but the brand does not match the partnership brief.','SC01','2025-03-13T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0199','A075','engaged','A second contact at the brand responded; the original person has not replied.','SC01','2025-01-26T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0231','A090','engaged','A second contact at the brand responded; the original person has not replied.','SC01','2025-02-22T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0093','A032','engaged','A contact responded; response alone does not establish brand fit.','SC01','2025-03-04T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0177','A064','unqualified','Contact interest exists, but the brand does not match the partnership brief.','SC01','2025-04-03T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0262','A105','dormant','No contact response recorded after repeated outreach.','SC01','2025-04-17T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0252','A100','engaged','A contact replied through a second acquisition channel; the original outreach had no response.','SC03','2025-02-25T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0075','A025','qualified','Audience and partnership fit confirmed through the conversation.','SC05','2025-03-04T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0283','A116','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-03-18T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0284','A116','dormant','No contact response recorded after repeated outreach.','SC01','2025-04-19T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0074','A025','engaged','A contact responded; response alone does not establish brand fit.','SC05','2025-03-04T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0401','A166','qualified','Audience and partnership fit confirmed through the conversation.','SC05','2025-02-26T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0419','A174','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC06','2025-02-02T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0391','A163','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC05','2025-01-31T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0097','A033','unqualified','Contact interest exists, but the brand does not match the partnership brief.','SC03','2025-03-11T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0372','A156','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC04','2025-02-26T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0200','A076','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-01-22T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0305','A127','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-03-20T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0392','A163','engaged','A contact responded; response alone does not establish brand fit.','SC05','2025-02-05T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0214','A082','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-03-05T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0270','A110','engaged','A contact responded; response alone does not establish brand fit.','SC01','2025-02-09T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0028','A010','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC05','2025-02-06T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0224','A087','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-01-24T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0061','A021','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC02','2025-03-11T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0149','A053','unqualified','Contact interest exists, but the brand does not match the partnership brief.','SC01','2025-01-27T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0171','A062','engaged','A contact responded; response alone does not establish brand fit.','SC01','2025-03-20T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0054','A018','qualified','Audience and partnership fit confirmed through the conversation.','SC02','2025-03-04T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0153','A055','engaged','A contact responded; response alone does not establish brand fit.','SC06','2025-02-10T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0241','A096','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-03-28T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0251','A100','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-02-09T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0226','A088','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-01-31T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0311','A130','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-01-25T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0381','A159','engaged','A contact responded; response alone does not establish brand fit.','SC04','2025-03-24T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0216','A083','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-03-12T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0245','A097','dormant','No contact response recorded after repeated outreach.','SC01','2025-02-20T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0174','A063','engaged','A contact replied through a second acquisition channel; the original outreach had no response.','SC03','2025-04-07T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0266','A108','dormant','No contact response recorded after repeated outreach.','SC01','2025-02-22T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0027','A009','qualified','Audience and partnership fit confirmed through the conversation.','SC02','2025-02-05T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0131','A047','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-02-13T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0361','A152','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC04','2025-01-29T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0202','A077','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-01-29T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0167','A061','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-03-08T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0036','A012','qualified','Audience and partnership fit confirmed through the conversation.','SC02','2025-02-14T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0090','A031','engaged','A contact responded; response alone does not establish brand fit.','SC06','2025-02-25T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0250','A099','unqualified','No viable sponsorship discussion is open after the response.','SC01','2025-02-07T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0228','A089','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-02-07T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0099','A034','dormant','No contact response recorded after repeated outreach.','SC06','2025-02-19T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0188','A069','dormant','No contact response recorded after repeated outreach.','SC01','2025-03-21T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0023','A008','engaged','A contact responded; response alone does not establish brand fit.','SC04','2025-02-02T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0162','A059','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-02-22T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0009','A003','qualified','Audience and partnership fit confirmed through the conversation.','SC04','2025-03-15T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0327','A137','dormant','No contact response recorded after repeated outreach.','SC03','2025-04-16T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0234','A092','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-02-28T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0129','A046','engaged','A contact responded; response alone does not establish brand fit.','SC06','2025-02-08T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0076','A026','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-02-16T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0374','A157','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC04','2025-03-05T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0275','A112','engaged','A contact responded; response alone does not establish brand fit.','SC01','2025-02-23T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0112','A039','dormant','No contact response recorded after repeated outreach.','SC03','2025-03-21T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0148','A053','engaged','A contact responded; response alone does not establish brand fit.','SC01','2025-01-27T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0031','A011','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC04','2025-01-17T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0172','A062','unqualified','No viable sponsorship discussion is open after the response.','SC01','2025-03-20T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0011','A004','engaged','A contact responded; response alone does not establish brand fit.','SC02','2025-01-31T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0287','A118','dormant','No contact response recorded after repeated outreach.','SC01','2025-02-19T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0160','A058','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-02-15T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0384','A160','engaged','A contact responded; response alone does not establish brand fit.','SC04','2025-03-31T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0136','A048','qualified','Audience and partnership fit confirmed through the conversation.','SC03','2025-02-22T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0053','A018','engaged','A contact responded; response alone does not establish brand fit.','SC02','2025-03-04T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0356','A150','engaged','A contact responded; response alone does not establish brand fit.','SC03','2025-01-23T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0329','A138','engaged','A contact responded; response alone does not establish brand fit.','SC03','2025-03-27T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0369','A155','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC04','2025-02-19T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0045','A015','qualified','Audience and partnership fit confirmed through the conversation.','SC02','2025-02-23T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0347','A146','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC03','2025-03-03T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0320','A134','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-02-22T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0254','A101','dormant','No contact response recorded after repeated outreach.','SC01','2025-03-20T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0259','A104','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-03-09T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0004','A002','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC05','2025-01-15T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0055','A019','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC05','2025-03-05T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0387','A161','qualified','Audience and partnership fit confirmed through the conversation.','SC05','2025-01-23T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0183','A067','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-02-03T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0344','A144','qualified','Audience and partnership fit confirmed through the conversation.','SC03','2025-02-22T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0017','A006','engaged','A contact responded; response alone does not establish brand fit.','SC05','2025-02-15T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0249','A099','engaged','A contact responded; response alone does not establish brand fit.','SC01','2025-02-07T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0088','A030','engaged','A contact responded; response alone does not establish brand fit.','SC03','2025-02-18T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0069','A023','qualified','Audience and partnership fit confirmed through the conversation.','SC04','2025-02-18T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0079','A027','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC03','2025-02-23T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0050','A017','engaged','A contact responded; response alone does not establish brand fit.','SC04','2025-03-01T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0277','A113','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-02-25T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0145','A052','engaged','A contact responded; response alone does not establish brand fit.','SC06','2025-01-21T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0341','A143','dormant','No contact response recorded after repeated outreach.','SC03','2025-03-14T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0362','A152','engaged','A contact responded; response alone does not establish brand fit.','SC04','2025-02-03T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0222','A086','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-01-17T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0209','A080','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-02-19T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0125','A044','dormant','No contact response recorded after repeated outreach.','SC01','2025-02-23T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0035','A012','engaged','A contact responded; response alone does not establish brand fit.','SC02','2025-02-14T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0351','A147','unqualified','Contact interest exists, but the brand does not match the partnership brief.','SC03','2025-03-15T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0345','A145','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC03','2025-02-24T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0321','A134','dormant','No contact response recorded after repeated outreach.','SC01','2025-03-26T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0312','A130','dormant','No contact response recorded after repeated outreach.','SC01','2025-02-26T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0132','A047','engaged','A contact responded; response alone does not establish brand fit.','SC01','2025-02-15T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0410','A170','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC05','2025-03-21T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0295','A122','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-02-13T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0397','A165','engaged','A contact responded; response alone does not establish brand fit.','SC05','2025-02-19T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0354','A149','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC03','2025-03-24T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0052','A018','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC02','2025-03-02T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0133','A047','qualified','Audience and partnership fit confirmed through the conversation.','SC01','2025-02-15T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0316','A132','engaged','A contact responded; response alone does not establish brand fit.','SC01','2025-02-13T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0382','A159','qualified','Audience and partnership fit confirmed through the conversation.','SC04','2025-03-24T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0304','A126','dormant','No contact response recorded after repeated outreach.','SC01','2025-04-14T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0087','A030','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC03','2025-02-16T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0242','A096','engaged','A contact responded; response alone does not establish brand fit.','SC01','2025-04-02T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0323','A135','dormant','No contact response recorded after repeated outreach.','SC01','2025-04-02T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0408','A169','engaged','A contact responded; response alone does not establish brand fit.','SC05','2025-03-19T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0215','A082','dormant','No contact response recorded after repeated outreach.','SC01','2025-04-06T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0182','A066','unqualified','No viable sponsorship discussion is open after the response.','SC01','2025-02-01T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0243','A096','unqualified','Contact interest exists, but the brand does not match the partnership brief.','SC01','2025-04-02T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0165','A060','engaged','A contact responded; response alone does not establish brand fit.','SC01','2025-03-06T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0281','A115','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-03-11T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0080','A027','engaged','A contact responded; response alone does not establish brand fit.','SC03','2025-03-04T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0411','A170','engaged','A contact responded; response alone does not establish brand fit.','SC05','2025-03-26T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0248','A099','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-02-02T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0364','A153','engaged','A contact responded; response alone does not establish brand fit.','SC04','2025-02-10T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0037','A013','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC05','2025-01-31T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0417','A173','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC06','2025-01-26T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0288','A119','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-01-23T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0175','A064','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-03-29T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0213','A081','dormant','No contact response recorded after repeated outreach.','SC01','2025-03-30T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0380','A159','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC04','2025-03-19T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0104','A036','qualified','Audience and partnership fit confirmed through the conversation.','SC03','2025-01-30T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0060','A020','qualified','Audience and partnership fit confirmed through the conversation.','SC04','2025-03-10T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0016','A006','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC05','2025-01-15T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0334','A140','engaged','A contact replied through a second acquisition channel; the original outreach had no response.','SC01','2025-02-05T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0412','A170','unqualified','Contact interest exists, but the brand does not match the partnership brief.','SC05','2025-03-26T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0178','A065','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-01-20T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0193','A072','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-03-10T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0033','A011','qualified','Audience and partnership fit confirmed through the conversation.','SC04','2025-02-11T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0064','A022','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC05','2025-01-19T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0272','A111','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-02-11T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0313','A131','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-02-01T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0261','A105','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-03-16T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0211','A080','unqualified','Contact interest exists, but the brand does not match the partnership brief.','SC01','2025-02-24T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0185','A068','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-02-10T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0137','A049','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC06','2025-02-27T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0144','A052','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC06','2025-01-19T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0358','A151','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC04','2025-01-22T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0181','A066','engaged','A contact responded; response alone does not establish brand fit.','SC01','2025-02-01T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0343','A144','engaged','A contact responded; response alone does not establish brand fit.','SC03','2025-02-22T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0395','A164','engaged','A contact responded; response alone does not establish brand fit.','SC05','2025-02-12T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0279','A114','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-03-04T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0330','A138','qualified','Audience and partnership fit confirmed through the conversation.','SC03','2025-03-27T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0227','A088','engaged','A contact responded; response alone does not establish brand fit.','SC01','2025-02-05T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0430','A179','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC06','2025-03-09T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0428','A178','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC06','2025-03-02T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0236','A093','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-03-07T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0239','A094','dormant','No contact response recorded after repeated outreach.','SC01','2025-04-15T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0359','A151','engaged','A contact responded; response alone does not establish brand fit.','SC04','2025-01-27T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0258','A103','dormant','No contact response recorded after repeated outreach.','SC01','2025-04-03T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0393','A163','qualified','Audience and partnership fit confirmed through the conversation.','SC05','2025-02-05T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0278','A113','dormant','No contact response recorded after repeated outreach.','SC01','2025-03-29T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0310','A129','dormant','No contact response recorded after repeated outreach.','SC01','2025-02-19T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0096','A033','engaged','A contact responded; response alone does not establish brand fit.','SC03','2025-03-11T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0161','A058','dormant','No contact response recorded after repeated outreach.','SC01','2025-03-19T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0409','A169','qualified','Audience and partnership fit confirmed through the conversation.','SC05','2025-03-19T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0333','A140','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC03','2025-01-20T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0084','A028','qualified','Audience and partnership fit confirmed through the conversation.','SC06','2025-02-04T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0404','A167','qualified','Audience and partnership fit confirmed through the conversation.','SC05','2025-03-05T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0350','A147','engaged','A contact responded; response alone does not establish brand fit.','SC03','2025-03-15T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0233','A091','dormant','No contact response recorded after repeated outreach.','SC01','2025-03-25T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0235','A092','dormant','No contact response recorded after repeated outreach.','SC01','2025-04-01T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0388','A162','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC05','2025-01-24T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0285','A117','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-03-25T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0238','A094','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-03-14T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0168','A061','engaged','A contact responded; response alone does not establish brand fit.','SC01','2025-03-13T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0342','A144','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC03','2025-02-17T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0015','A005','qualified','Audience and partnership fit confirmed through the conversation.','SC03','2025-02-10T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0336','A141','engaged','A contact responded; response alone does not establish brand fit.','SC03','2025-02-01T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0057','A019','qualified','Audience and partnership fit confirmed through the conversation.','SC05','2025-03-07T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0306','A128','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-03-27T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0103','A036','engaged','A contact responded; response alone does not establish brand fit.','SC03','2025-01-30T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0220','A085','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-03-26T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0425','A177','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC06','2025-02-23T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0013','A005','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC03','2025-01-15T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0163','A059','dormant','No contact response recorded after repeated outreach.','SC01','2025-03-26T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0432','A180','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC06','2025-03-16T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0184','A067','dormant','No contact response recorded after repeated outreach.','SC01','2025-03-07T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0139','A050','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-03-06T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0386','A161','engaged','A contact responded; response alone does not establish brand fit.','SC05','2025-01-23T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0302','A125','dormant','No contact response recorded after repeated outreach.','SC01','2025-04-07T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0205','A078','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-02-05T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0164','A060','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-03-01T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0071','A024','engaged','A contact responded; response alone does not establish brand fit.','SC02','2025-02-25T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0187','A069','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-02-17T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0157','A057','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC03','2025-02-08T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0155','A056','engaged','A contact responded; response alone does not establish brand fit.','SC01','2025-02-17T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0390','A162','qualified','Audience and partnership fit confirmed through the conversation.','SC05','2025-01-29T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0119','A042','engaged','A contact responded; response alone does not establish brand fit.','SC03','2025-03-13T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0073','A025','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC05','2025-02-09T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0308','A128','unqualified','Contact interest exists, but the brand does not match the partnership brief.','SC01','2025-04-01T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0293','A121','engaged','A contact responded; response alone does not establish brand fit.','SC01','2025-02-11T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0366','A154','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC04','2025-02-12T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0120','A042','qualified','Audience and partnership fit confirmed through the conversation.','SC03','2025-03-13T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0101','A035','engaged','A contact responded; response alone does not establish brand fit.','SC01','2025-01-23T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0029','A010','engaged','A contact responded; response alone does not establish brand fit.','SC05','2025-02-08T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0151','A054','dormant','No contact response recorded after repeated outreach.','SC03','2025-03-04T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0426','A177','engaged','A contact responded; response alone does not establish brand fit.','SC06','2025-02-28T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0383','A160','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC04','2025-03-26T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0006','A002','qualified','Audience and partnership fit confirmed through the conversation.','SC05','2025-01-27T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0300','A124','dormant','No contact response recorded after repeated outreach.','SC01','2025-03-31T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0415','A172','engaged','A contact responded; response alone does not establish brand fit.','SC06','2025-02-11T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0190','A070','engaged','A second contact at the brand responded; the original person has not replied.','SC01','2025-03-04T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0138','A049','dormant','No contact response recorded after repeated outreach.','SC06','2025-03-30T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0203','A077','engaged','A contact responded; response alone does not establish brand fit.','SC01','2025-02-03T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0077','A026','engaged','A contact responded; response alone does not establish brand fit.','SC01','2025-02-24T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0051','A017','qualified','Audience and partnership fit confirmed through the conversation.','SC04','2025-03-01T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0086','A029','dormant','No contact response recorded after repeated outreach.','SC01','2025-03-12T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0135','A048','engaged','A contact responded; response alone does not establish brand fit.','SC03','2025-02-22T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0274','A112','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-02-18T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0063','A021','qualified','Audience and partnership fit confirmed through the conversation.','SC02','2025-03-13T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0267','A109','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-01-28T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0264','A107','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-03-30T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0318','A133','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-02-15T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0291','A120','engaged','A contact responded; response alone does not establish brand fit.','SC01','2025-02-04T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0083','A028','engaged','A contact responded; response alone does not establish brand fit.','SC06','2025-02-04T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0197','A074','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-03-24T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0339','A142','engaged','A contact responded; response alone does not establish brand fit.','SC03','2025-02-08T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0298','A123','dormant','No contact response recorded after repeated outreach.','SC01','2025-03-24T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0247','A098','dormant','No contact response recorded after repeated outreach.','SC01','2025-02-27T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0352','A148','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC03','2025-03-17T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0156','A056','qualified','Audience and partnership fit confirmed through the conversation.','SC01','2025-02-17T12:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0399','A166','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC05','2025-02-21T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0319','A133','dormant','No contact response recorded after repeated outreach.','SC01','2025-03-19T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0289','A119','dormant','No contact response recorded after repeated outreach.','SC01','2025-02-24T18:00:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0158','A057','engaged','A contact responded; response alone does not establish brand fit.','SC03','2025-02-24T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0002','A001','engaged','A contact responded; response alone does not establish brand fit.','SC02','2025-03-04T11:20:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0269','A110','unreviewed','Brand added to sponsorship research; fit has not been assessed.','SC01','2025-02-04T08:30:00+05:30');
INSERT INTO qualification_history(history_id,brand_id,qualification_status,reason,sponsor_campaign_id,effective_at) VALUES ('BQ0127','A045','engaged','A contact responded; response alone does not establish brand fit.','SC03','2025-02-01T11:20:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O044','Daybreak Collective festival partnership','A043','SCON085','SC06','cash','2025-01-23T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O004','Mosaic Mobility festival partnership','A003','SCON005','SC04','cash','2025-03-20T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O048','Evergreen Pantry festival partnership','A047','SCON093','SC01','cash','2025-02-20T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O040','Daybreak Devices festival partnership','A039','SCON077','SC03','cash','2025-02-25T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O041','Daybreak Active festival partnership','A040','SCON079','SC06','cash','2025-03-04T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O036','Cedar Threads festival partnership','A035','SCON069','SC01','cash','2025-01-28T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O029','Cedar Studio festival partnership','A028','SCON055','SC06','cash','2025-02-09T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O027','Bramble Works festival partnership','A026','SCON051','SC01','cash','2025-03-01T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O035','Cedar Wellness festival partnership','A034','SCON067','SC06','cash','2025-01-21T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O006','Cobalt Learning festival partnership','A005','SCON009','SC03','cash','2025-02-15T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O021','Bramble Active festival partnership','A020','SCON039','SC04','cash','2025-03-15T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O046','Daybreak Threads festival partnership','A045','SCON089','SC03','cash','2025-02-06T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O011','Aster Active festival partnership','A010','SCON019','SC05','cash','2025-02-13T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O049','Evergreen Studio festival partnership','A048','SCON095','SC03','cash','2025-02-27T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O058','Fable Pantry festival partnership','A057','SCON113','SC03','cash','2025-03-01T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O043','Daybreak Living festival partnership','A042','SCON083','SC03','cash','2025-03-18T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O012','Aster Learning festival partnership','A011','SCON021','SC04','cash','2025-02-16T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O015','Aster Wellness festival partnership','A014','SCON027','SC04','cash','2025-02-25T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O017','Aster Works festival partnership','A016','SCON031','SC05','cash','2025-03-03T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O025','Bramble Wellness festival partnership','A024','SCON047','SC02','in_kind','2025-03-02T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O022','Bramble Learning festival partnership','A021','SCON041','SC02','cash','2025-03-18T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O010','Aster Devices festival partnership','A009','SCON017','SC02','cash','2025-02-10T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O008','Aster Pantry festival partnership','A007','SCON013','SC05','cash','2025-02-04T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O034','Cedar Collective festival partnership','A033','SCON065','SC03','cash','2025-03-16T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O028','Cedar Pantry festival partnership','A027','SCON053','SC03','cash','2025-03-09T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O054','Evergreen Collective festival partnership','A053','SCON105','SC01','cash','2025-02-01T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O055','Evergreen Wellness festival partnership','A054','SCON107','SC03','cash','2025-02-08T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O026','Bramble Threads festival partnership','A025','SCON049','SC05','in_kind','2025-03-09T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O050','Evergreen Devices festival partnership','A049','SCON097','SC06','cash','2025-03-06T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O014','Aster Collective festival partnership','A013','SCON025','SC05','cash','2025-02-22T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O005','Harbor Beverages festival partnership','A004','SCON007','SC02','in_kind','2025-02-05T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O057','Evergreen Works festival partnership','A056','SCON111','SC01','cash','2025-02-22T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O003','Juniper Foods festival partnership','A002','SCON003','SC05','cash','2025-02-01T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O045','Daybreak Wellness festival partnership','A044','SCON087','SC01','cash','2025-01-30T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O042','Daybreak Learning festival partnership','A041','SCON081','SC01','cash','2025-03-11T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O013','Aster Living festival partnership','A012','SCON023','SC02','cash','2025-02-19T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O023','Bramble Living festival partnership','A022','SCON043','SC05','cash','2025-03-21T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O001','Beardo festival partnership','A001','SCON001','SC02','cash','2025-03-03T11:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O039','Daybreak Studio festival partnership','A038','SCON075','SC01','cash','2025-02-18T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O019','Bramble Studio festival partnership','A018','SCON035','SC02','cash','2025-03-09T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O053','Evergreen Living festival partnership','A052','SCON103','SC06','cash','2025-01-25T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O032','Cedar Learning festival partnership','A031','SCON061','SC06','cash','2025-03-02T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O047','Daybreak Works festival partnership','A046','SCON091','SC06','cash','2025-02-13T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O033','Cedar Living festival partnership','A032','SCON063','SC01','cash','2025-03-09T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O052','Evergreen Learning festival partnership','A051','SCON101','SC03','cash','2025-03-20T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O024','Bramble Collective festival partnership','A023','SCON045','SC04','in_kind','2025-02-23T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O009','Aster Studio festival partnership','A008','SCON015','SC04','cash','2025-02-07T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O056','Evergreen Threads festival partnership','A055','SCON109','SC06','cash','2025-02-15T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O020','Bramble Devices festival partnership','A019','SCON037','SC05','cash','2025-03-12T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O037','Cedar Works festival partnership','A036','SCON071','SC03','cash','2025-02-04T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O031','Cedar Active festival partnership','A030','SCON059','SC03','cash','2025-02-23T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O007','Maple Devices festival partnership','A006','SCON011','SC05','cash','2025-02-20T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O016','Aster Threads festival partnership','A015','SCON029','SC02','cash','2025-02-28T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O038','Daybreak Pantry festival partnership','A037','SCON073','SC06','cash','2025-02-11T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O018','Bramble Pantry festival partnership','A017','SCON033','SC04','cash','2025-03-06T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O002','Beardo additional sampling activation','A001','SCON001','SC02','cash','2025-03-24T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O051','Evergreen Active festival partnership','A050','SCON099','SC01','cash','2025-03-13T09:00:00+05:30');
INSERT INTO opportunities(opportunity_id,opportunity_name,brand_id,primary_contact_id,sponsor_campaign_id,support_type,created_at) VALUES ('O030','Cedar Devices festival partnership','A029','SCON057','SC01','cash','2025-02-16T09:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00162','O037','A036','T03','prospecting',55000,0,'2025-02-04T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00161','O036','A035','T01','contacted',40000,0,'2025-01-31T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00217','O054','A053','T01','negotiating',135000,0,'2025-02-13T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00196','O048','A047','T01','contacted',80000,0,'2025-02-23T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00059','O012','A011','T05','negotiating',110000,0,'2025-02-24T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00055','O011','A010','T01','partner_confirmed',95000,95000,'2025-02-23T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00191','O046','A045','T03','contacted',40000,0,'2025-02-09T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00188','O044','A043','T05','lost',125000,0,'2025-02-10T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00041','O009','A008','T05','prospecting',65000,0,'2025-02-07T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00149','O032','A031','T05','proposal_sent',55000,0,'2025-03-09T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00202','O049','A048','T03','negotiating',135000,0,'2025-03-11T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00103','O021','A020','T05','proposal_sent',125000,0,'2025-03-20T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00152','O033','A032','T01','proposal_sent',80000,0,'2025-03-16T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00076','O016','A015','T03','prospecting',50000,0,'2025-02-28T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00066','O014','A013','T01','prospecting',90000,0,'2025-02-22T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00095','O019','A018','T03','partner_confirmed',95000,95000,'2025-03-19T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00014','O003','A002','T01','partner_confirmed',120000,120000,'2025-02-12T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00148','O032','A031','T05','contacted',55000,0,'2025-03-05T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00182','O043','A042','T03','proposal_sent',80000,0,'2025-03-25T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00030','O006','A005','T01','withdrawn',80000,0,'2025-03-20T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00087','O018','A017','T05','contacted',80000,0,'2025-03-08T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00200','O049','A048','T03','contacted',125000,0,'2025-03-02T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00012','O003','A002','T01','proposal_sent',120000,0,'2025-02-06T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00015','O004','A003','T01','prospecting',150000,0,'2025-03-20T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00004','O001','A001','T01','negotiating',200000,0,'2025-03-06T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00097','O020','A019','T01','contacted',110000,0,'2025-03-14T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00077','O016','A015','T03','contacted',50000,0,'2025-03-02T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00164','O037','A036','T03','proposal_sent',55000,0,'2025-02-11T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00069','O014','A013','T01','negotiating',90000,0,'2025-03-02T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00102','O021','A020','T05','contacted',125000,0,'2025-03-17T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00025','O006','A005','T01','prospecting',80000,0,'2025-02-15T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00170','O039','A038','T01','contacted',125000,0,'2025-02-21T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00071','O015','A014','T05','prospecting',105000,0,'2025-02-25T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00134','O027','A026','T01','negotiating',70000,0,'2025-03-10T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00111','O023','A022','T01','prospecting',105000,0,'2025-03-21T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00021','O005','A004','T05','contacted',100000,0,'2025-02-08T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00113','O023','A022','T01','proposal_sent',105000,0,'2025-03-26T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00042','O009','A008','T05','contacted',65000,0,'2025-02-09T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00173','O039','A038','T01','lost',125000,0,'2025-03-08T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00046','O010','A009','T03','prospecting',80000,0,'2025-02-10T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00036','O008','A007','T01','prospecting',50000,0,'2025-02-04T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00101','O021','A020','T05','prospecting',125000,0,'2025-03-15T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00219','O055','A054','T03','prospecting',25000,0,'2025-02-08T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00212','O053','A052','T05','proposal_sent',80000,0,'2025-02-01T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00011','O003','A002','T01','contacted',120000,0,'2025-02-03T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00068','O014','A013','T01','proposal_sent',90000,0,'2025-02-27T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00063','O013','A012','T03','proposal_sent',125000,0,'2025-02-24T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00031','O007','A006','T01','prospecting',90000,0,'2025-02-20T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00197','O048','A047','T01','proposal_sent',80000,0,'2025-02-27T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00180','O043','A042','T03','prospecting',80000,0,'2025-03-18T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00193','O047','A046','T05','contacted',55000,0,'2025-02-16T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00045','O009','A008','T05','partner_confirmed',65000,65000,'2025-02-17T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00073','O015','A014','T05','proposal_sent',105000,0,'2025-03-02T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00163','O037','A036','T03','contacted',55000,0,'2025-02-07T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00160','O036','A035','T01','prospecting',40000,0,'2025-01-28T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00003','O001','A001','T01','proposal_sent',200000,0,'2025-03-05T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00112','O023','A022','T01','contacted',105000,0,'2025-03-23T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00185','O044','A043','T05','contacted',125000,0,'2025-01-26T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00016','O004','A003','T01','contacted',150000,0,'2025-03-23T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00048','O010','A009','T03','proposal_sent',80000,0,'2025-02-15T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00079','O016','A015','T03','negotiating',50000,0,'2025-03-08T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00203','O049','A048','T03','lost',125000,0,'2025-03-17T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00126','O026','A025','T05','prospecting',60000,0,'2025-03-09T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00099','O020','A019','T01','negotiating',110000,0,'2025-03-20T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00089','O018','A017','T05','negotiating',80000,0,'2025-03-14T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00166','O038','A037','T05','contacted',80000,0,'2025-02-14T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00186','O044','A043','T05','proposal_sent',125000,0,'2025-01-30T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00001','O001','A001','T01','prospecting',200000,0,'2025-03-03T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00123','O025','A024','T05','proposal_sent',45000,0,'2025-03-07T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00050','O010','A009','T03','partner_confirmed',80000,80000,'2025-02-20T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00153','O033','A032','T01','negotiating',90000,0,'2025-03-21T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00157','O034','A033','T03','negotiating',135000,0,'2025-03-28T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00179','O042','A041','T01','proposal_sent',55000,0,'2025-03-18T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00133','O027','A026','T01','proposal_sent',70000,0,'2025-03-06T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00204','O050','A049','T05','prospecting',25000,0,'2025-03-06T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00207','O052','A051','T03','prospecting',55000,0,'2025-03-20T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00020','O005','A004','T05','prospecting',100000,0,'2025-02-05T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00146','O031','A030','T03','contacted',40000,0,'2025-02-26T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00033','O007','A006','T01','proposal_sent',90000,0,'2025-02-24T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00085','O017','A016','T01','partner_confirmed',65000,65000,'2025-03-13T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00143','O029','A028','T05','lost',125000,0,'2025-02-27T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00210','O053','A052','T05','prospecting',80000,0,'2025-01-25T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00168','O038','A037','T05','negotiating',90000,0,'2025-02-23T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00093','O019','A018','T03','proposal_sent',95000,0,'2025-03-14T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00108','O022','A021','T03','proposal_sent',90000,0,'2025-03-23T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00035','O007','A006','T01','partner_confirmed',90000,90000,'2025-03-01T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00140','O029','A028','T05','contacted',125000,0,'2025-02-12T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00214','O054','A053','T01','prospecting',125000,0,'2025-02-01T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00176','O041','A040','T05','contacted',40000,0,'2025-03-07T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00067','O014','A013','T01','contacted',90000,0,'2025-02-24T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00054','O011','A010','T01','negotiating',95000,0,'2025-02-21T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00156','O034','A033','T03','proposal_sent',125000,0,'2025-03-23T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00032','O007','A006','T01','contacted',90000,0,'2025-02-22T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00029','O006','A005','T01','partner_confirmed',80000,80000,'2025-02-25T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00119','O024','A023','T05','negotiating',35000,0,'2025-03-03T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00022','O005','A004','T05','proposal_sent',100000,0,'2025-02-11T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00139','O029','A028','T05','prospecting',125000,0,'2025-02-09T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00109','O022','A021','T03','negotiating',90000,0,'2025-03-26T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00088','O018','A017','T05','proposal_sent',80000,0,'2025-03-11T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00058','O012','A011','T05','proposal_sent',110000,0,'2025-02-21T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00040','O008','A007','T01','partner_confirmed',50000,50000,'2025-02-14T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00110','O022','A021','T03','partner_confirmed',90000,90000,'2025-03-28T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00121','O025','A024','T05','prospecting',45000,0,'2025-03-02T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00227','O058','A057','T03','proposal_sent',80000,0,'2025-03-08T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00013','O003','A002','T01','negotiating',120000,0,'2025-02-10T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00092','O019','A018','T03','contacted',95000,0,'2025-03-11T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00120','O024','A023','T05','partner_confirmed',35000,35000,'2025-03-05T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00129','O026','A025','T05','negotiating',60000,0,'2025-03-17T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00096','O020','A019','T01','prospecting',110000,0,'2025-03-12T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00083','O017','A016','T01','proposal_sent',65000,0,'2025-03-08T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00051','O011','A010','T01','prospecting',95000,0,'2025-02-13T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00222','O057','A056','T01','prospecting',55000,0,'2025-02-22T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00131','O027','A026','T01','prospecting',70000,0,'2025-03-01T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00195','O048','A047','T01','prospecting',80000,0,'2025-02-20T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00114','O023','A022','T01','negotiating',105000,0,'2025-03-29T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00081','O017','A016','T01','prospecting',65000,0,'2025-03-03T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00008','O002','A001','T05','proposal_sent',30000,0,'2025-03-29T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00049','O010','A009','T03','negotiating',80000,0,'2025-02-18T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00201','O049','A048','T03','proposal_sent',125000,0,'2025-03-06T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00128','O026','A025','T05','proposal_sent',60000,0,'2025-03-14T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00145','O031','A030','T03','prospecting',40000,0,'2025-02-23T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00225','O058','A057','T03','prospecting',80000,0,'2025-03-01T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00115','O023','A022','T01','partner_confirmed',105000,105000,'2025-03-31T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00125','O025','A024','T05','partner_confirmed',45000,45000,'2025-03-12T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00154','O034','A033','T03','prospecting',125000,0,'2025-03-16T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00105','O021','A020','T05','partner_confirmed',125000,125000,'2025-03-25T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00117','O024','A023','T05','contacted',35000,0,'2025-02-25T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00158','O034','A033','T03','lost',125000,0,'2025-04-03T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00107','O022','A021','T03','contacted',90000,0,'2025-03-20T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00039','O008','A007','T01','negotiating',50000,0,'2025-02-12T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00056','O012','A011','T05','prospecting',110000,0,'2025-02-16T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00177','O042','A041','T01','prospecting',55000,0,'2025-03-11T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00116','O024','A023','T05','prospecting',35000,0,'2025-02-23T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00024','O005','A004','T05','partner_confirmed',100000,100000,'2025-02-18T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00010','O003','A002','T01','prospecting',120000,0,'2025-02-01T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00194','O047','A046','T05','proposal_sent',55000,0,'2025-02-20T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00205','O051','A050','T01','prospecting',40000,0,'2025-03-13T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00091','O019','A018','T03','prospecting',95000,0,'2025-03-09T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00118','O024','A023','T05','proposal_sent',35000,0,'2025-02-28T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00038','O008','A007','T01','proposal_sent',50000,0,'2025-02-09T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00136','O028','A027','T01','contacted',110000,0,'2025-03-11T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00206','O051','A050','T01','contacted',40000,0,'2025-03-16T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00142','O029','A028','T05','negotiating',135000,0,'2025-02-21T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00211','O053','A052','T05','contacted',80000,0,'2025-01-28T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00190','O046','A045','T03','prospecting',40000,0,'2025-02-06T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00228','O058','A057','T03','negotiating',90000,0,'2025-03-13T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00070','O014','A013','T01','partner_confirmed',90000,90000,'2025-03-04T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00174','O040','A039','T03','prospecting',25000,0,'2025-02-25T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00183','O043','A042','T03','negotiating',90000,0,'2025-03-30T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00009','O002','A001','T05','lost',30000,0,'2025-04-03T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00043','O009','A008','T05','proposal_sent',65000,0,'2025-02-12T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00064','O013','A012','T03','negotiating',125000,0,'2025-02-27T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00094','O019','A018','T03','negotiating',95000,0,'2025-03-17T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00047','O010','A009','T03','contacted',80000,0,'2025-02-12T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00065','O013','A012','T03','partner_confirmed',125000,125000,'2025-03-01T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00072','O015','A014','T05','contacted',105000,0,'2025-02-27T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00124','O025','A024','T05','negotiating',45000,0,'2025-03-10T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00060','O012','A011','T05','partner_confirmed',110000,110000,'2025-02-26T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00104','O021','A020','T05','negotiating',125000,0,'2025-03-23T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00220','O056','A055','T05','prospecting',40000,0,'2025-02-15T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00086','O018','A017','T05','prospecting',80000,0,'2025-03-06T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00135','O028','A027','T01','prospecting',110000,0,'2025-03-09T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00226','O058','A057','T03','contacted',80000,0,'2025-03-04T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00184','O044','A043','T05','prospecting',125000,0,'2025-01-23T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00187','O044','A043','T05','negotiating',135000,0,'2025-02-04T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00189','O045','A044','T01','prospecting',25000,0,'2025-01-30T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00165','O038','A037','T05','prospecting',80000,0,'2025-02-11T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00052','O011','A010','T01','contacted',95000,0,'2025-02-15T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00208','O052','A051','T03','contacted',55000,0,'2025-03-23T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00019','O004','A003','T01','partner_confirmed',150000,150000,'2025-04-02T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00090','O018','A017','T05','partner_confirmed',80000,80000,'2025-03-16T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00155','O034','A033','T03','contacted',125000,0,'2025-03-19T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00132','O027','A026','T01','contacted',70000,0,'2025-03-03T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00127','O026','A025','T05','contacted',60000,0,'2025-03-11T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00159','O035','A034','T05','prospecting',25000,0,'2025-01-21T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00122','O025','A024','T05','contacted',45000,0,'2025-03-04T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00167','O038','A037','T05','proposal_sent',80000,0,'2025-02-18T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00074','O015','A014','T05','negotiating',105000,0,'2025-03-05T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00216','O054','A053','T01','proposal_sent',125000,0,'2025-02-08T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00084','O017','A016','T01','negotiating',65000,0,'2025-03-11T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00223','O057','A056','T01','contacted',55000,0,'2025-02-25T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00006','O002','A001','T05','prospecting',30000,0,'2025-03-24T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00082','O017','A016','T01','contacted',65000,0,'2025-03-05T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00080','O016','A015','T03','partner_confirmed',50000,50000,'2025-03-10T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00150','O033','A032','T01','prospecting',80000,0,'2025-03-09T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00137','O028','A027','T01','proposal_sent',110000,0,'2025-03-14T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00053','O011','A010','T01','proposal_sent',95000,0,'2025-02-18T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00209','O052','A051','T03','proposal_sent',55000,0,'2025-03-27T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00175','O041','A040','T05','prospecting',40000,0,'2025-03-04T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00151','O033','A032','T01','contacted',80000,0,'2025-03-12T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00141','O029','A028','T05','proposal_sent',125000,0,'2025-02-16T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00044','O009','A008','T05','negotiating',65000,0,'2025-02-15T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00078','O016','A015','T03','proposal_sent',50000,0,'2025-03-05T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00028','O006','A005','T01','negotiating',80000,0,'2025-02-23T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00221','O056','A055','T05','contacted',40000,0,'2025-02-18T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00075','O015','A014','T05','partner_confirmed',105000,105000,'2025-03-07T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00224','O057','A056','T01','proposal_sent',55000,0,'2025-03-01T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00098','O020','A019','T01','proposal_sent',110000,0,'2025-03-17T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00147','O032','A031','T05','prospecting',55000,0,'2025-03-02T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00005','O001','A001','T01','partner_confirmed',200000,200000,'2025-03-08T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00037','O008','A007','T01','contacted',50000,0,'2025-02-06T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00192','O047','A046','T05','prospecting',55000,0,'2025-02-13T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00171','O039','A038','T01','proposal_sent',125000,0,'2025-02-25T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00178','O042','A041','T01','contacted',55000,0,'2025-03-14T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00218','O054','A053','T01','lost',125000,0,'2025-02-19T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00213','O053','A052','T05','negotiating',90000,0,'2025-02-06T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00172','O039','A038','T01','negotiating',135000,0,'2025-03-02T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00198','O048','A047','T01','negotiating',90000,0,'2025-03-04T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00007','O002','A001','T05','contacted',30000,0,'2025-03-26T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00034','O007','A006','T01','negotiating',90000,0,'2025-02-27T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00106','O022','A021','T03','prospecting',90000,0,'2025-03-18T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00144','O030','A029','T01','prospecting',25000,0,'2025-02-16T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00057','O012','A011','T05','contacted',110000,0,'2025-02-18T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00061','O013','A012','T03','prospecting',125000,0,'2025-02-19T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00062','O013','A012','T03','contacted',125000,0,'2025-02-21T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00017','O004','A003','T01','proposal_sent',150000,0,'2025-03-26T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00215','O054','A053','T01','contacted',125000,0,'2025-02-04T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00199','O049','A048','T03','prospecting',125000,0,'2025-02-27T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00018','O004','A003','T01','negotiating',150000,0,'2025-03-31T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00130','O026','A025','T05','partner_confirmed',60000,60000,'2025-03-19T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00027','O006','A005','T01','proposal_sent',80000,0,'2025-02-20T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00138','O028','A027','T01','negotiating',110000,0,'2025-03-18T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00169','O039','A038','T01','prospecting',125000,0,'2025-02-18T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00023','O005','A004','T05','negotiating',100000,0,'2025-02-16T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00181','O043','A042','T03','contacted',80000,0,'2025-03-21T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00002','O001','A001','T01','contacted',200000,0,'2025-03-04T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00026','O006','A005','T01','contacted',80000,0,'2025-02-17T12:00:00+05:30');
INSERT INTO opportunity_history(history_id,opportunity_id,brand_id,owner_id,stage,proposed_value_inr,confirmed_value_inr,effective_at) VALUES ('OH00100','O020','A019','T01','partner_confirmed',110000,110000,'2025-03-22T12:00:00+05:30');
INSERT INTO activations(activation_id,brand_id,opportunity_id,attendee_campaign_id,attendee_campaign_name,activation_note,linked_at) VALUES ('L001','A001','O001','C03','Creator Partners','Sponsor-supported attendee campaign activation. This link records an association; it does not establish incremental visitor impact.','2025-03-10T12:00:00+05:30');
INSERT INTO activations(activation_id,brand_id,opportunity_id,attendee_campaign_id,attendee_campaign_name,activation_note,linked_at) VALUES ('L002','A003','O004','C04','College Partnerships','Sponsor-supported attendee campaign activation. This link records an association; it does not establish incremental visitor impact.','2025-04-03T12:00:00+05:30');
INSERT INTO activations(activation_id,brand_id,opportunity_id,attendee_campaign_id,attendee_campaign_name,activation_note,linked_at) VALUES ('L003','A006','O007','C07','Community Groups','Sponsor-supported attendee campaign activation. This link records an association; it does not establish incremental visitor impact.','2025-03-02T12:00:00+05:30');
INSERT INTO data_quality_log(stage,table_name,check_name,severity,record_id,detail) VALUES ('ingest','event','import_retry_dedup','info',NULL,'raw=1 exact_duplicates_removed=0 id_conflicts=0 kept=1');
INSERT INTO data_quality_log(stage,table_name,check_name,severity,record_id,detail) VALUES ('ingest','targets','import_retry_dedup','info',NULL,'raw=2 exact_duplicates_removed=0 id_conflicts=0 kept=2');
INSERT INTO data_quality_log(stage,table_name,check_name,severity,record_id,detail) VALUES ('ingest','brands','import_retry_dedup','info',NULL,'raw=180 exact_duplicates_removed=0 id_conflicts=0 kept=180');
INSERT INTO data_quality_log(stage,table_name,check_name,severity,record_id,detail) VALUES ('ingest','contacts','import_retry_dedup','info',NULL,'raw=270 exact_duplicates_removed=0 id_conflicts=0 kept=270');
INSERT INTO data_quality_log(stage,table_name,check_name,severity,record_id,detail) VALUES ('ingest','sponsor_campaigns','import_retry_dedup','info',NULL,'raw=6 exact_duplicates_removed=0 id_conflicts=0 kept=6');
INSERT INTO data_quality_log(stage,table_name,check_name,severity,record_id,detail) VALUES ('ingest','interactions','import_retry_dedup','info',NULL,'raw=953 exact_duplicates_removed=3 id_conflicts=0 kept=950');
INSERT INTO data_quality_log(stage,table_name,check_name,severity,record_id,detail) VALUES ('ingest','qualification_history','import_retry_dedup','info',NULL,'raw=434 exact_duplicates_removed=1 id_conflicts=0 kept=433');
INSERT INTO data_quality_log(stage,table_name,check_name,severity,record_id,detail) VALUES ('ingest','opportunities','import_retry_dedup','info',NULL,'raw=58 exact_duplicates_removed=0 id_conflicts=0 kept=58');
INSERT INTO data_quality_log(stage,table_name,check_name,severity,record_id,detail) VALUES ('ingest','opportunity_history','import_retry_dedup','info',NULL,'raw=230 exact_duplicates_removed=2 id_conflicts=0 kept=228');
INSERT INTO data_quality_log(stage,table_name,check_name,severity,record_id,detail) VALUES ('ingest','activations','import_retry_dedup','info',NULL,'raw=3 exact_duplicates_removed=0 id_conflicts=0 kept=3');
INSERT INTO data_quality_log(stage,table_name,check_name,severity,record_id,detail) VALUES ('validate','opportunity_history','confirmed_then_withdrawn','info','O006','prospecting > contacted > proposal_sent > negotiating > partner_confirmed > withdrawn');
INSERT INTO data_quality_log(stage,table_name,check_name,severity,record_id,detail) VALUES ('validate','interactions','records_on_or_after_festival_start','info',NULL,'2 rows on/after 2025-04-12T10:00:00+05:30');
INSERT INTO data_quality_log(stage,table_name,check_name,severity,record_id,detail) VALUES ('validate','qualification_history','records_on_or_after_festival_start','info',NULL,'10 rows on/after 2025-04-12T10:00:00+05:30');
UPDATE team SET role='Owns Warm Partner Introductions and Brand Leader LinkedIn; closes deals' WHERE owner_id='T01';
UPDATE team SET role='Owns Brand Discovery Email, Partner Interest Form and Past Conversation Revival; sources brands, owns no deals' WHERE owner_id='T02';
UPDATE team SET role='Closes deals (no campaign ownership)' WHERE owner_id='T03';
UPDATE team SET role='Owns Creator Network Referrals; closes deals' WHERE owner_id='T05';
INSERT INTO stage_config VALUES ('prospecting',1,3,10);
INSERT INTO stage_config VALUES ('contacted',2,3,8);
INSERT INTO stage_config VALUES ('proposal_sent',3,5,5);
INSERT INTO stage_config VALUES ('negotiating',4,2,2);
INSERT INTO stage_config VALUES ('partner_confirmed',5,NULL,0);
INSERT INTO stage_config VALUES ('lost',6,NULL,NULL);
INSERT INTO stage_config VALUES ('withdrawn',7,NULL,NULL);
INSERT INTO app_config VALUES ('stall_days',14,'No stage movement for this many days marks an open deal as stalled');
INSERT INTO app_config VALUES ('qualified_to_opp_max_days',4,'Every won warm brand got an opportunity within 4 days of qualifying');
INSERT INTO app_config VALUES ('invoice_within_days',1,'Policy: invoice confirmed cash deals within 1 business day');
INSERT INTO app_config VALUES ('acquisition_budget_inr',100000,'Planned acquisition budget (assumption, not source data)');
INSERT INTO campaign_plan(sponsor_campaign_id) SELECT sponsor_campaign_id FROM sponsor_campaigns;
SELECT seed_plan_defaults();  -- strategies, budget lines, team-hours (planning assumptions)
COMMIT;
