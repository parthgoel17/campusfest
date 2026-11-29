import { NextResponse } from "next/server";
import { sql } from "@/lib/db";

export const dynamic = "force-dynamic";

/** Deployment self-check: database reachability, seed completeness and configuration (never prints secrets). */
export async function GET() {
  const url = process.env.DATABASE_URL ?? "";
  const out: Record<string, unknown> = {
    env: {
      DATABASE_URL_set: Boolean(url),
      // Port only: 5432 is the session pooler this app needs (6543, the transaction pooler, breaks parameterised queries).
      DATABASE_URL_port: url.match(/:(\d+)\//)?.[1] ?? null,
      GEMINI_API_KEY_set: Boolean(process.env.GEMINI_API_KEY),
      APP_PASSCODE_set: Boolean(process.env.APP_PASSCODE),
    },
  };
  const step = async (name: string, f: () => Promise<unknown>) => {
    try { out[name] = await f(); } catch (e) { out[name] = { error: e instanceof Error ? e.message : String(e) }; }
  };
  await step("connection", async () => (await sql`SELECT current_setting('TimeZone') AS tz`)[0]);
  await step("event", async () => (await sql`SELECT event_name, history_start::text, history_end::text, event_starts_at::text FROM event`));
  await step("row_counts", async () => (await sql`SELECT
      (SELECT count(*) FROM brands) AS brands, (SELECT count(*) FROM interactions) AS interactions,
      (SELECT count(*) FROM qualification_history) AS qualification_history, (SELECT count(*) FROM opportunities) AS opportunities,
      (SELECT count(*) FROM opportunity_history) AS opportunity_history, (SELECT count(*) FROM stage_config) AS stage_config,
      (SELECT count(*) FROM app_config) AS app_config, (SELECT count(*) FROM campaign_plan) AS campaign_plan`)[0]);
  await step("expected_counts", async () => ({ brands: 180, interactions: 950, qualification_history: 433, opportunities: 58, opportunity_history: 228, stage_config: 7, app_config: 4, campaign_plan: 6 }));
  await step("reference_a", async () => {
    const k = (await sql`SELECT kpis('2025-04-20'::date) AS k`)[0].k as Record<string, unknown>;
    return { qualified_brands: k.qualified_brands, confirmed_partnerships: k.confirmed_partnerships, confirmed_cash_value_inr: k.confirmed_cash_value_inr, expected: "60 / 24 / 2000000" };
  });
  // Parameterised queries are what every page uses; poolers in transaction mode can break them.
  const withTimeout = <T,>(p: Promise<T>, ms = 8000) =>
    Promise.race([p, new Promise<never>((_, rej) => setTimeout(() => rej(new Error(`timed out after ${ms / 1000}s`)), ms))]);
  await step("parameterised_tagged", async () => (await withTimeout(sql`SELECT ${"2025-04-20"}::date::text AS d`))[0]);
  await step("parameterised_function", async () => {
    const r = await withTimeout(sql.unsafe("SELECT kpis($1) AS v", ["2025-04-20"] as never[]));
    return { confirmed_partnerships: (r[0].v as Record<string, unknown>).confirmed_partnerships };
  });
  // Confirms the latest setup SQL has run (forecast calibration, packages, team of 6).
  await step("plan_setup", async () => {
    const r = await withTimeout(sql`SELECT (forecast_calibration()->'historical'->>'cash_deals')::int AS calibration_cash_deals,
      (SELECT count(*) FROM packages)::int AS package_tiers, (SELECT coalesce(sum(capacity),0) FROM packages)::int AS packages,
      (SELECT coalesce(sum(hours_per_week),0) FROM team)::int AS team_hours_per_week,
      (SELECT count(*) FROM plan_settings)::int AS saved_plan_settings`);
    return { ...r[0], expected: "20 cash deals, 6 tiers, 34 packages, 60 team-hours" };
  });
  if (JSON.stringify(out).includes("EMAXCONNSESSION")) {
    out.hint = "The Supabase session pooler is full (15 clients). Connections free up within minutes once idle instances stop; " +
      "this build uses one connection per instance. If it persists, raise the pool size in Supabase's connection pooling settings.";
  }
  const ok = !Object.values(out).some((v) => v && typeof v === "object" && "error" in (v as object));
  return NextResponse.json({ ok, ...out }, { status: ok ? 200 : 500 });
}
