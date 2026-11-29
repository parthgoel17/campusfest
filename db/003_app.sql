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
