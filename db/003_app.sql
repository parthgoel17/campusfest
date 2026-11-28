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
CREATE OR REPLACE FUNCTION app_create_invoice(
  p_opportunity_id text, p_amount bigint, p_issued date, p_due date, p_terms text DEFAULT NULL,
  p_source text DEFAULT 'app', p_actor text DEFAULT 'user'
) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE o record; already bigint; i invoices;
BEGIN
  SELECT * INTO o FROM opps_asof(p_issued) WHERE opportunity_id = p_opportunity_id;
  IF NOT FOUND OR o.stage <> 'partner_confirmed' THEN
    RAISE EXCEPTION 'Opportunity % is not a confirmed partnership as of %', p_opportunity_id, p_issued; END IF;
  IF o.support_type <> 'cash' THEN RAISE EXCEPTION 'In-kind partnerships are not invoiced for cash'; END IF;
  SELECT coalesce(sum(amount_inr),0) INTO already FROM invoices WHERE opportunity_id = p_opportunity_id AND status <> 'void';
  IF already + p_amount > o.confirmed_value_inr THEN
    RAISE EXCEPTION 'Invoices (%) would exceed confirmed value (%)', already + p_amount, o.confirmed_value_inr; END IF;
  INSERT INTO invoices(opportunity_id, amount_inr, issued_at, due_at, terms, source)
  VALUES (p_opportunity_id, p_amount, app_ts(p_issued), cf_eod(p_due), p_terms, p_source) RETURNING * INTO i;
  PERFORM app_log(p_actor, 'create_invoice', 'invoice', i.invoice_id::text, to_jsonb(i));
  RETURN to_jsonb(i);
END $$;

CREATE OR REPLACE FUNCTION app_record_payment(
  p_invoice_id bigint, p_amount bigint, p_received date, p_source text DEFAULT 'app', p_actor text DEFAULT 'user'
) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE i invoices; paid bigint; pm payments;
BEGIN
  SELECT * INTO i FROM invoices WHERE invoice_id = p_invoice_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Invoice % not found', p_invoice_id; END IF;
  SELECT coalesce(sum(amount_inr),0) INTO paid FROM payments WHERE invoice_id = p_invoice_id;
  IF paid + p_amount > i.amount_inr THEN RAISE EXCEPTION 'Payment exceeds outstanding amount (%)', i.amount_inr - paid; END IF;
  INSERT INTO payments(invoice_id, amount_inr, received_at, source) VALUES (p_invoice_id, p_amount, app_ts(p_received), p_source)
  RETURNING * INTO pm;
  IF paid + p_amount = i.amount_inr THEN UPDATE invoices SET status = 'paid' WHERE invoice_id = p_invoice_id; END IF;
  PERFORM app_log(p_actor, 'record_payment', 'invoice', p_invoice_id::text, to_jsonb(pm));
  RETURN to_jsonb(pm);
END $$;

-- ---------------------------------------------------------------- reset (for graders / demos)
CREATE OR REPLACE FUNCTION app_reset_to_source() RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE n jsonb;
BEGIN
  n := jsonb_build_object(
    'opportunity_versions', (SELECT count(*) FROM opportunity_history WHERE source <> 'historical'),
    'opportunities', (SELECT count(*) FROM opportunities WHERE source <> 'historical'),
    'qualification_versions', (SELECT count(*) FROM qualification_history WHERE source <> 'historical'),
    'tasks', (SELECT count(*) FROM tasks), 'invoices', (SELECT count(*) FROM invoices));
  DELETE FROM payments; DELETE FROM invoices; DELETE FROM tasks;
  DELETE FROM opportunity_history WHERE source <> 'historical';
  DELETE FROM opportunities WHERE source <> 'historical';
  DELETE FROM qualification_history WHERE source <> 'historical';
  UPDATE campaign_plan SET status='active', decision=NULL, decision_rationale=NULL, updated_at=now(), updated_by='reset';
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
