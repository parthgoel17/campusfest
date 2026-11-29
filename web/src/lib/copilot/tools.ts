import "server-only";
import { readFn, sql } from "@/lib/db";
import type { PipelineRow, Unworked } from "@/lib/types";
import { evaluate } from "./calc";
import { getForecast } from "@/lib/forecast/server";
import { ValidationError } from "@/lib/forecast/validate";
import { BASE_PLAN, STRETCH_PLAN, DEFAULT_UNCERTAINTY } from "@/lib/forecast/engine";

type Json = Record<string, unknown>;
export type Proposal =
  | { kind: "task"; id: string; title: string; description?: string; owner_id?: string; due_date?: string; priority?: string; related_type?: string; related_id?: string; evidence: string }
  | { kind: "campaign_decision"; id: string; campaign_id: string; decision: string; status?: string; rationale: string };

const date = { type: "string", description: "Snapshot date YYYY-MM-DD (end of day IST). Omit to use the date the user is viewing." };

export const TOOL_DECLARATIONS = [
  { name: "get_kpis", description: "Headline metrics at a date: brands, outreach, qualified brands vs goal, opportunities, proposals, confirmed partnerships vs goal, confirmed cash/in-kind value, open pipeline, lost/withdrawn, win rate, days to festival, cash_collected_inr = cash received BEFORE THE FESTIVAL (the objective; null when no receipts exist), plus after-festival and total receipts, split into recorded (app) and simulated (demo).", parametersJsonSchema: { type: "object", properties: { as_of: date } } },
  { name: "get_funnel", description: "Stage-by-stage funnel counts and conversion from the previous stage at a date.", parametersJsonSchema: { type: "object", properties: { as_of: date } } },
  { name: "get_campaign_performance", description: "Per acquisition campaign: attempts, follow-ups, replies, reply rate, meetings, qualified brands, deals, open/confirmed/lost, confirmed cash value, open pipeline value, win rate, plus the team's saved plan status/decision/budget.", parametersJsonSchema: { type: "object", properties: { as_of: date } } },
  { name: "get_follow_up_effect", description: "Reply, positive-reply and meeting rates by message number (1st, 2nd, 3rd touch to the same contact) per campaign.", parametersJsonSchema: { type: "object", properties: { as_of: date } } },
  { name: "get_pipeline", description: "Deals with stage, value, owner, days in stage and alert state (on_track / at_risk / stalled / closed) with reasons and open tasks. Filter to keep results small.", parametersJsonSchema: { type: "object", properties: {
      as_of: date,
      alert: { type: "string", enum: ["on_track", "at_risk", "stalled", "closed", "open"], description: "open = every non-closed deal" },
      channel_group: { type: "string", enum: ["warm", "cold"] },
      stage: { type: "string" }, owner_name: { type: "string" }, sponsor_campaign_id: { type: "string" },
      limit: { type: "integer", description: "Max rows, default 30" } } } },
  { name: "get_unworked_qualified_brands", description: "Brands whose latest status is qualified but that have no opportunity yet, with days waiting, whether overdue (>4 days), source campaign and channel group.", parametersJsonSchema: { type: "object", properties: { as_of: date } } },
  { name: "get_stage_durations", description: "Days between stages for deals that reached confirmation (min/median/max). These are the alert thresholds.", parametersJsonSchema: { type: "object", properties: { as_of: date } } },
  { name: "get_breakdown", description: "Deal outcomes grouped by owner, industry, channel_group, campaign or support_type.", parametersJsonSchema: { type: "object", properties: { as_of: date, by: { type: "string", enum: ["owner", "industry", "channel_group", "campaign", "support_type"] } }, required: ["by"] } },
  { name: "get_timeseries", description: "Qualified brands, confirmed partnerships (with goals in force), confirmed cash value and open pipeline at regular snapshots between two dates.", parametersJsonSchema: { type: "object", properties: { start: { type: "string" }, end: { type: "string" }, step_days: { type: "integer" } }, required: ["start", "end"] } },
  { name: "compare_snapshots", description: "Headline metrics at two dates and the change between them. Use for 'what changed' or trend questions.", parametersJsonSchema: { type: "object", properties: { date_a: { type: "string" }, date_b: { type: "string" } }, required: ["date_a", "date_b"] } },
  { name: "get_cash_summary", description: "Confirmed cash vs invoiced vs collected (before the festival, after it, total; recorded vs simulated) vs overdue, per deal, plus receipts held on deals that are no longer confirmed. The source data has no invoices or receipts; only app-entered or simulated records appear.", parametersJsonSchema: { type: "object", properties: { as_of: date } } },
  { name: "get_tasks", description: "Tasks in the management tool with owner, due date, status, priority, link and origin.", parametersJsonSchema: { type: "object", properties: { status: { type: "string", enum: ["open", "all", "done"] } } } },
  { name: "get_resources", description: "Acquisition budget (approved, planned, committed, spent, remaining) by line and strategy, and team-hours per week available vs allocated by person and strategy. These are planning inputs entered in the app, not source data.", parametersJsonSchema: { type: "object", properties: {} } },
  { name: "run_forecast", description: "Run the sponsorship forecast engine, the same one and the same settings as the Plan page. With no overrides it returns exactly the forecast the user sees on the Plan page (their saved settings, 300 simulations, fixed seed). Overrides are a what-if applied on top of the saved settings and are NOT saved. It reports cash received before the festival under business as usual, the base plan and the stretch plan in three payment worlds (10/30/60-day median delays); Shapley attribution of cash and of extra deal work per strategy (S1-S6); effort-based ranking (team-hours, rupees per hour, robustness class); weekly team workload against capacity; stress tests (payment follow-up effect 0/10/25%, signing deadline 10/5/3 days, add-on take-up 0/40/60%, stretch without S3/S4, 2/4/8 hours per worked opportunity); inventory use. Optional overrides: base/stretch levers (fractions, e.g. 0.3 = 30%), uncertainty settings, effort hours. Out-of-range values are rejected with the allowed range.", parametersJsonSchema: { type: "object", properties: {
      base: { type: "object", description: "Lever overrides for the base plan, e.g. {\"s3_referral_uplift\": 0.4}. Keys: s1_recovery, s1_quality, s2_reminder_effect, s2_advance_pilot, s2_acceptance_loss, s2_gating_effect, s3_referral_uplift, s4_inbound_uplift, s5_premium, s5_premium_acceptance, s5_addon, s5_addon_price, s5_addon_acceptance, s5_addon_cap, s6_extension, s6_volume_uplift" },
      stretch: { type: "object", description: "Lever overrides for the stretch plan (same keys)" },
      uncertainty: { type: "object", description: "Overrides: sigma, invoice_lag_days, rejection_bias (random|slow_payers|high_value), withdrawal_rate, signing_deadline_days" },
      include_app_edits: { type: "boolean", description: "Calibrate on the data including app edits instead of the original 2025 dataset (default: the Plan page's choice)" },
      effort: { type: "object", description: "Overrides in hours: hours_per_worked_opportunity (default 4), hours_per_prospect (0.5), hours_per_cash_deal_collection (1)" } } } },
  { name: "lookup", description: "Find a brand, opportunity or campaign by name or ID and return its record and history up to the snapshot date (records dated after it are excluded).", parametersJsonSchema: { type: "object", properties: { query: { type: "string" }, as_of: date }, required: ["query"] } },
  { name: "get_package_fill", description: "Live package inventory per tier as of the snapshot: confirmed cash deals, probability-weighted open pipeline (close rates from deals already closed by the snapshot), expected fill, remaining slots, the Slide 3 status (under 70%, 70-90%, over 90%, sold out) and the recommended action. Deal tiers are set on the deal or inferred from its value.", parametersJsonSchema: { type: "object", properties: { as_of: date } } },
  { name: "get_data_coverage", description: "What the data can and cannot answer (no cash receipts, no costs, no loss reasons, no package/tier, no causal proof). Call before answering anything that may depend on missing data.", parametersJsonSchema: { type: "object", properties: {} } },
  { name: "calculate", description: "Exact arithmetic. Use for every calculation (sums, ratios, percentages, projections). Supports + - * / ^ ( ) and numbers.", parametersJsonSchema: { type: "object", properties: { expression: { type: "string" } }, required: ["expression"] } },
  { name: "run_sql", description: "Read-only SQL (one SELECT/WITH statement, max 200 rows, 4s timeout) for questions the other tools cannot answer. Prefer the metric tools for standard metrics so definitions stay consistent. Remember as-of rules: filter timestamps with < cf_cutoff('YYYY-MM-DD'::date) and use qual_asof(date)/opps_asof(date) for latest versions.", parametersJsonSchema: { type: "object", properties: { query: { type: "string" } }, required: ["query"] } },
  { name: "propose_task", description: "Propose a task for the user to confirm. Does NOT create it. Use when an insight implies a concrete action.", parametersJsonSchema: { type: "object", properties: {
      title: { type: "string" }, description: { type: "string" }, owner_id: { type: "string", description: "Team owner_id, e.g. T01" },
      due_date: { type: "string", description: "YYYY-MM-DD" }, priority: { type: "string", enum: ["high", "medium", "low"] },
      related_type: { type: "string", enum: ["brand", "opportunity", "campaign", "strategy", "invoice"] }, related_id: { type: "string" },
      evidence: { type: "string", description: "The specific numbers from tool results that justify this task" } }, required: ["title", "evidence"] } },
  { name: "propose_campaign_decision", description: "Propose a scale/change/stop/hold decision for a campaign for the user to confirm. Does NOT save it.", parametersJsonSchema: { type: "object", properties: {
      campaign_id: { type: "string" }, decision: { type: "string", enum: ["scale", "change", "stop", "hold"] },
      status: { type: "string", enum: ["active", "experiment", "paused", "stopped"] }, rationale: { type: "string" } }, required: ["campaign_id", "decision", "rationale"] } },
];

function compactPipeline(r: PipelineRow) {
  return {
    opportunity_id: r.opportunity_id, brand: r.brand_name, brand_id: r.brand_id, campaign: r.campaign_name, channel_group: r.channel_group,
    support_type: r.support_type, stage: r.stage, proposed_value_inr: r.proposed_value_inr, confirmed_value_inr: r.confirmed_value_inr,
    owner: r.owner_name, owner_id: r.owner_id, stage_since: r.stage_since, days_in_stage: r.days_in_stage, alert: r.alert,
    alert_reasons: r.alert_reasons, brand_qualification: r.brand_qualification, open_tasks: r.open_tasks,
    edited_in_app: r.version_source !== "historical",
  };
}

const FORBIDDEN = /\b(insert|update|delete|drop|alter|create|grant|revoke|truncate|copy|call|do|vacuum|analyze|lock|listen|notify|set|reset|pg_sleep|dblink|lo_import|lo_export)\b/i;

async function runSql(query: string) {
  const q = query.trim().replace(/;\s*$/, "");
  if (q.includes(";")) return { error: "Only one statement is allowed." };
  if (!/^(select|with)\b/i.test(q)) return { error: "Only SELECT or WITH queries are allowed." };
  if (FORBIDDEN.test(q.replace(/'[^']*'/g, "''"))) return { error: "Query contains a disallowed keyword." };
  try {
    const rows = await sql.begin("read only", async (tx) => {
      await tx.unsafe("SET LOCAL statement_timeout = '4s'");
      return tx.unsafe(`SELECT * FROM (${q}) AS q LIMIT 201`);
    });
    const arr = Array.from(rows as unknown as Json[]);
    return { row_count: Math.min(arr.length, 200), truncated: arr.length > 200, rows: arr.slice(0, 200) };
  } catch (e) {
    return { error: e instanceof Error ? e.message : String(e) };
  }
}

/** Entity detail as of a snapshot: every query is cut off at the end of `asOf` (IST), so nothing
 *  that happened later (e.g. a withdrawal) can reach the model when viewing an earlier date. */
async function lookup(query: string, asOf: string) {
  const like = `%${query.trim()}%`;
  const id = query.trim();
  const brands = await sql`SELECT * FROM brands WHERE created_at < cf_cutoff(${asOf}::date) AND (brand_id ILIKE ${id} OR brand_name ILIKE ${like}) LIMIT 5`;
  const opps = await sql`SELECT * FROM opportunities WHERE created_at < cf_cutoff(${asOf}::date) AND (opportunity_id ILIKE ${id} OR opportunity_name ILIKE ${like}) LIMIT 5`;
  const camps = await sql`SELECT * FROM sponsor_campaigns WHERE created_at < cf_cutoff(${asOf}::date) AND (sponsor_campaign_id ILIKE ${id} OR campaign_name ILIKE ${like}) LIMIT 5`;
  const out: Json = { as_of: asOf, note: "Only records dated on or before as_of are included.", brands: [], opportunities: [], campaigns: camps };
  for (const b of brands) {
    const bid = b.brand_id as string;
    (out.brands as Json[]).push({
      ...b,
      contacts: await sql`SELECT contact_id, contact_name, job_title FROM contacts WHERE brand_id=${bid} AND (created_at IS NULL OR created_at < cf_cutoff(${asOf}::date))`,
      qualification_history: await sql`SELECT qualification_status, reason, sponsor_campaign_id, effective_at, source FROM qualification_history
        WHERE brand_id=${bid} AND effective_at < cf_cutoff(${asOf}::date) ORDER BY effective_at`,
      interactions: await sql`SELECT event_type, outcome, sponsor_campaign_id, occurred_at FROM interactions
        WHERE brand_id=${bid} AND occurred_at < cf_cutoff(${asOf}::date) ORDER BY occurred_at`,
      opportunities: await sql`SELECT opportunity_id, support_type, sponsor_campaign_id, created_at FROM opportunities
        WHERE brand_id=${bid} AND created_at < cf_cutoff(${asOf}::date)`,
    });
  }
  for (const o of opps) {
    const oid = o.opportunity_id as string;
    (out.opportunities as Json[]).push({
      ...o,
      history: await sql`SELECT h.stage, h.proposed_value_inr, h.confirmed_value_inr, t.owner_name, h.effective_at, h.source, h.note
        FROM opportunity_history h LEFT JOIN team t USING(owner_id)
        WHERE opportunity_id=${oid} AND h.effective_at < cf_cutoff(${asOf}::date) ORDER BY effective_at`,
      invoices: await sql`SELECT invoice_id, amount_inr, issued_at, due_at, status, source FROM invoices
        WHERE opportunity_id=${oid} AND issued_at < cf_cutoff(${asOf}::date)`,
      payments: await sql`SELECT p.amount_inr, p.received_at, p.source FROM payments p JOIN invoices i USING(invoice_id)
        WHERE i.opportunity_id=${oid} AND p.received_at < cf_cutoff(${asOf}::date)`,
      tasks: await sql`SELECT task_id, title, status, due_date FROM tasks WHERE related_type='opportunity' AND related_id=${oid}`,
      activations: await sql`SELECT attendee_campaign_name, activation_note, linked_at FROM activations
        WHERE opportunity_id=${oid} AND linked_at < cf_cutoff(${asOf}::date)`,
    });
  }
  if (!brands.length && !opps.length && !camps.length) return { as_of: asOf, result: "No brand, opportunity or campaign with that name or ID exists as of this date." };
  return out;
}

const KPI_DIFF_KEYS = ["qualified_brands", "opportunities_created", "opportunities_reached_proposal", "open_opportunities", "open_pipeline_value_inr",
  "confirmed_partnerships", "confirmed_cash_partnerships", "confirmed_cash_value_inr", "confirmed_in_kind_value_inr", "lost_opportunities", "withdrawn_opportunities", "outreach_attempts"];

/** Dates from the driver become IST wall-clock strings so the model never misreads UTC. */
function ist(v: unknown): unknown {
  if (v instanceof Date) {
    const t = new Date(v.getTime() + 5.5 * 3600 * 1000).toISOString().slice(0, 19);
    return `${t}+05:30`;
  }
  if (Array.isArray(v)) return v.map(ist);
  if (v && typeof v === "object") return Object.fromEntries(Object.entries(v).map(([k, x]) => [k, ist(x)]));
  return v;
}

export async function executeTool(name: string, args: Json, ctx: { asOf: string; proposals: Proposal[] }): Promise<Json> {
  return ist(await executeToolRaw(name, args, ctx)) as Json;
}

async function executeToolRaw(name: string, args: Json, ctx: { asOf: string; proposals: Proposal[] }): Promise<Json> {
  const d = (args.as_of as string) || ctx.asOf;
  switch (name) {
    case "get_kpis": return readFn("kpis", d);
    case "get_funnel": return { as_of: d, stages: await readFn("funnel", d) };
    case "get_campaign_performance": return { as_of: d, campaigns: await readFn("campaign_performance", d) };
    case "get_follow_up_effect": return { as_of: d, rows: await readFn("follow_up_effect", d) };
    case "get_pipeline": {
      let rows = await readFn<PipelineRow[]>("pipeline", d);
      const a = args.alert as string | undefined;
      if (a === "open") rows = rows.filter((r) => r.alert !== "closed");
      else if (a) rows = rows.filter((r) => r.alert === a);
      if (args.channel_group) rows = rows.filter((r) => r.channel_group === args.channel_group);
      if (args.stage) rows = rows.filter((r) => r.stage === args.stage);
      if (args.owner_name) rows = rows.filter((r) => r.owner_name?.toLowerCase().includes(String(args.owner_name).toLowerCase()));
      if (args.sponsor_campaign_id) rows = rows.filter((r) => r.sponsor_campaign_id === args.sponsor_campaign_id);
      const limit = Number(args.limit) || 30;
      return { as_of: d, total_matching: rows.length, total_value_inr: rows.reduce((s, r) => s + (r.stage === "partner_confirmed" ? r.confirmed_value_inr : r.proposed_value_inr), 0), returned: Math.min(limit, rows.length), deals: rows.slice(0, limit).map(compactPipeline) };
    }
    case "get_unworked_qualified_brands": {
      const rows = await readFn<Unworked[]>("unworked_qualified", d);
      return { as_of: d, count: rows.length, warm: rows.filter((r) => r.channel_group === "warm").length, overdue: rows.filter((r) => r.overdue).length, brands: rows };
    }
    case "get_stage_durations": return { as_of: d, transitions: await readFn("stage_durations", d) };
    case "get_breakdown": return { as_of: d, by: args.by, rows: await readFn("breakdown", d, String(args.by)) };
    case "get_timeseries": return { points: await readFn("timeseries", String(args.start), String(args.end), Number(args.step_days) || 7) };
    case "compare_snapshots": {
      const [a, b] = await Promise.all([readFn<Json>("kpis", String(args.date_a)), readFn<Json>("kpis", String(args.date_b))]);
      const change: Json = {};
      for (const k of KPI_DIFF_KEYS) change[k] = (Number(b[k]) || 0) - (Number(a[k]) || 0);
      return { date_a: a, date_b: b, change_b_minus_a: change };
    }
    case "get_cash_summary": return readFn("cash_summary", d);
    case "get_package_fill": return readFn("package_fill", d);
    case "get_tasks": {
      const st = (args.status as string) || "open";
      const rows = await sql`SELECT t.task_id, t.title, t.description, t.owner_id, tm.owner_name, to_char(t.due_date,'YYYY-MM-DD') AS due_date, t.priority, t.status, t.related_type, t.related_id, t.origin, t.evidence
        FROM tasks t LEFT JOIN team tm USING(owner_id)
        WHERE ${st} = 'all' OR (${st} = 'open' AND t.status IN ('todo','in_progress')) OR (${st} = 'done' AND t.status = 'done') ORDER BY t.due_date NULLS LAST`;
      return { count: rows.length, tasks: rows, overdue_relative_to: d };
    }
    case "lookup": return lookup(String(args.query ?? ""), d);
    case "get_data_coverage": return readFn("data_coverage");
    case "get_resources": return readFn("resource_summary");
    case "run_forecast": {
      const ov: Record<string, unknown> = {};
      for (const k of ["base", "stretch", "uncertainty", "effort", "include_app_edits"]) if (args[k] !== undefined) ov[k] = args[k];
      let f;
      try { f = await getForecast(Object.keys(ov).length ? { overrides: ov } : {}); }
      catch (e) { if (e instanceof ValidationError) return { error: e.message, problems: e.problems }; throw e; }
      const r0 = (v: number) => Math.round(v), r1 = (v: number) => Number(v.toFixed(1));
      const brief = (sc: (typeof f.worlds)[number]["bau"]) => ({
        cash_before_festival_p10: r0(sc.cash_before_festival.p10), cash_before_festival_p50: r0(sc.cash_before_festival.p50),
        cash_before_festival_p90: r0(sc.cash_before_festival.p90), cash_before_festival_mean: r0(sc.cash_before_festival.mean),
        confirmed_cash_value_mean: r0(sc.confirmed_cash_value.mean), cash_deals_mean: r1(sc.cash_deals.mean), addons_mean: r1(sc.mean_addons),
        sponsors_turned_away: r1(sc.mean_rejected_demand), budgets_of_sponsors_turned_away_inr: r0(sc.mean_rejected_demand_value),
        moved_to_cheaper_package: r1(sc.mean_downgraded), worked_opportunities: r1(sc.mean_worked),
        tiers_sold: Object.fromEntries(sc.tier_utilisation.map((t) => [t.id, `${t.mean_sold.toFixed(1)}/${t.capacity}`])),
        workload: sc.workload && { total_hours: r0(sc.workload.total_hours.mean), busiest_week_mean_hours: r0(sc.workload.peak_week_mean),
          busiest_week_p90_hours: r0(sc.workload.peak_week_p90), weeks_over_capacity: r1(sc.workload.weeks_over_capacity_mean), capacity_per_week: sc.workload.capacity_per_week } });
      const shap = (rows: (typeof f.worlds)[number]["shapley_base"]) => rows.map((r) => ({ factor: r.factor, mean_inr: r0(r.mean), share: Number(r.share_of_uplift.toFixed(3)), extra_worked_opportunities: r1(r.extra_worked) }));
      const rank = (rows: typeof f.ranking_base) => rows.map((r) => ({ factor: r.factor, name: r.name, class: r.classification, reason: r.reason,
        team_hours: r0(r.hours), programme_hours: r0(r.programme_hours), deal_work_hours: r0(r.variable_hours),
        worst_regret_per_hour: r.max_regret_per_hour === null ? null : r0(r.max_regret_per_hour),
        worst_world_cash_per_hour: r.worst_world_cash_per_hour === null ? null : r0(r.worst_world_cash_per_hour),
        cash_per_hour_moderate: r.central_cash_per_hour === null ? null : r0(r.central_cash_per_hour), saturation_note: r.saturation_note }));
      return {
        note: "Model output, not data. Strategy settings and workload hours are assumptions; payment worlds carry no probabilities. Shapley splits the MEAN uplift; headline figures are medians (P50). Figures assume the workload gets staffed (capacity is checked, not enforced). 'Robust' means robust to payment speed only, not to a strategy's own effect assumption.",
        settings: f.settings.source === "saved"
          ? `Plan page's saved settings (saved ${f.settings.saved_at})${f.settings.overrides ? " plus this what-if, not saved" : ""}`
          : `Default settings (none saved on the Plan page)${f.settings.overrides ? " plus this what-if, not saved" : ""}`,
        changed_from_defaults: {
          base: Object.fromEntries(Object.entries(f.params.base).filter(([k, v]) => BASE_PLAN[k as keyof typeof BASE_PLAN] !== v).map(([k, v]) => [k, { now: v, default: BASE_PLAN[k as keyof typeof BASE_PLAN] }])),
          stretch: Object.fromEntries(Object.entries(f.params.stretch).filter(([k, v]) => STRETCH_PLAN[k as keyof typeof STRETCH_PLAN] !== v).map(([k, v]) => [k, { now: v, default: STRETCH_PLAN[k as keyof typeof STRETCH_PLAN] }])),
          uncertainty: Object.fromEntries(Object.entries(f.params.uncertainty).filter(([k, v]) => DEFAULT_UNCERTAINTY[k as keyof typeof DEFAULT_UNCERTAINTY] !== v).map(([k, v]) => [k, { now: v, default: DEFAULT_UNCERTAINTY[k as keyof typeof DEFAULT_UNCERTAINTY] }])),
          include_app_edits: f.params.include_app_edits,
        },
        calibration_check: f.calibration_check, params: f.params,
        worlds: f.worlds.map((w) => ({ world: w.world, median_delay_days: w.median_delay_days,
          bau: brief(w.bau), base: brief(w.base), stretch: brief(w.stretch),
          mean_uplift_base: r0(w.uplift_base.mean), mean_uplift_stretch: r0(w.uplift_stretch.mean),
          shapley_base: shap(w.shapley_base), shapley_stretch: shap(w.shapley_stretch) })),
        ranking_base: rank(f.ranking_base), ranking_stretch: rank(f.ranking_stretch),
        effort_reconciliation: f.effort_reconciliation, stress_tests: f.sensitivities,
        ceilings: f.ceilings, deterministic_sensitivity: f.deterministic_sensitivity, assumptions: f.assumptions,
      };
    }
    case "calculate": {
      try { return { expression: args.expression, result: evaluate(String(args.expression)) }; }
      catch (e) { return { error: e instanceof Error ? e.message : String(e) }; }
    }
    case "run_sql": return runSql(String(args.query ?? ""));
    case "propose_task": {
      if (args.owner_id) {
        const ok = await sql`SELECT 1 FROM team WHERE owner_id=${String(args.owner_id)}`;
        if (!ok.length) return { error: `Unknown owner_id ${args.owner_id}. Valid IDs are in the system context.` };
      }
      const p: Proposal = { kind: "task", id: `p${ctx.proposals.length + 1}`, title: String(args.title), description: args.description as string | undefined,
        owner_id: args.owner_id as string | undefined, due_date: args.due_date as string | undefined, priority: (args.priority as string) || "medium",
        related_type: args.related_type as string | undefined, related_id: args.related_id as string | undefined, evidence: String(args.evidence) };
      ctx.proposals.push(p);
      return { status: "proposed_awaiting_user_confirmation", proposal_id: p.id, note: "Not created yet. Tell the user to confirm it with the Create task button." };
    }
    case "propose_campaign_decision": {
      const ok = await sql`SELECT campaign_name FROM sponsor_campaigns WHERE sponsor_campaign_id=${String(args.campaign_id)}`;
      if (!ok.length) return { error: `Unknown campaign ${args.campaign_id}.` };
      const p: Proposal = { kind: "campaign_decision", id: `p${ctx.proposals.length + 1}`, campaign_id: String(args.campaign_id), decision: String(args.decision),
        status: args.status as string | undefined, rationale: String(args.rationale) };
      ctx.proposals.push(p);
      return { status: "proposed_awaiting_user_confirmation", proposal_id: p.id, campaign: ok[0].campaign_name };
    }
    default: return { error: `Unknown tool ${name}` };
  }
}
