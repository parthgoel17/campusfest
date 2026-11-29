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
  'deals', (SELECT coalesce(jsonb_agg(to_jsonb(per_deal) ORDER BY confirmed_at), '[]'::jsonb) FROM per_deal)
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
CREATE OR REPLACE FUNCTION forecast_calibration() RETURNS jsonb LANGUAGE sql STABLE AS $$
WITH fest AS (SELECT event_starts_at AS f FROM event LIMIT 1),
d_end AS (SELECT default_as_of() AS p),
warm_first AS (
  SELECT i.brand_id, min(i.occurred_at) AS t,
         (array_agg(c.channel ORDER BY i.occurred_at))[1] AS channel
  FROM interactions i JOIN sponsor_campaigns c USING (sponsor_campaign_id)
  WHERE c.channel IN ('introduction','web_inbound') AND i.event_type IN ('introduction_received','web_inbound')
  GROUP BY i.brand_id),
q AS (SELECT * FROM qual_asof((SELECT p FROM d_end))),
o AS (SELECT o.* FROM opps_asof((SELECT p FROM d_end)) o JOIN sponsor_campaigns c USING (sponsor_campaign_id)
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
    (SELECT days_between((SELECT f FROM fest), min(h.effective_at)) FROM qualification_history h WHERE h.brand_id=b.brand_id AND h.qualification_status='qualified') AS qual_d,
    (SELECT days_between((SELECT f FROM fest), min(op.created_at)) FROM o op WHERE op.brand_id=b.brand_id) AS opp_d,
    (SELECT days_between((SELECT f FROM fest), min(h.effective_at)) FROM opportunity_history h JOIN o op USING (opportunity_id)
       WHERE op.brand_id=b.brand_id AND op.support_type='cash' AND op.stage='partner_confirmed' AND h.stage='partner_confirmed') AS conf_d
  FROM brand b WHERE b.cash_win),
cashv AS (SELECT confirmed_value_inr AS v FROM opps_asof((SELECT p FROM d_end)) WHERE stage='partner_confirmed' AND support_type='cash'),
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
                     (SELECT min(h.effective_at) FROM opportunity_history h WHERE h.opportunity_id=op.opportunity_id AND h.stage='partner_confirmed')),
                     'value_inr', op.confirmed_value_inr) ORDER BY op.opportunity_id)
                   FROM opps_asof((SELECT p FROM d_end)) op WHERE op.stage='partner_confirmed' AND op.support_type='cash'))
)
$$;
