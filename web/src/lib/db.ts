import "server-only";
import postgres from "postgres";

// Supabase: use the SESSION pooler URL (port 5432). The transaction pooler (6543) breaks parameterised
// queries with this driver (pages hang or receive undefined values).
const globalForSql = globalThis as unknown as { sql?: ReturnType<typeof postgres> };

export const sql =
  globalForSql.sql ??
  postgres(process.env.DATABASE_URL ?? "postgresql://postgres:postgres@localhost:5432/campusfest", {
    prepare: false,
    // Supabase's session pooler allows only 15 clients in total. Each Vercel instance gets its own pool, so keep
    // ONE connection per instance (queries from one request queue on it; they are fast) and release it quickly.
    max: Number(process.env.DB_POOL_MAX) || (process.env.VERCEL ? 1 : 3),
    idle_timeout: 5,
    max_lifetime: 60 * 5,
    connect_timeout: 10,
    // Report times in IST everywhere (jsonb output and Date parsing) and return int8 as numbers.
    connection: { TimeZone: "Asia/Kolkata" },
    types: { bigint: { to: 20, from: [20], parse: (x: string) => Number(x), serialize: (x: number) => String(x) } },
  });

if (process.env.NODE_ENV !== "production") globalForSql.sql = sql;

const READ_FNS = new Set([
  "kpis", "funnel", "campaign_performance", "follow_up_effect", "pipeline", "unworked_qualified",
  "stage_durations", "breakdown", "timeseries", "cash_summary", "task_summary", "data_coverage", "resource_summary", "forecast_calibration",
  "package_fill", "plan_settings_get", "packages_list",
]);

/** Call a whitelisted read function: SELECT fn($1, $2, ...) and return its jsonb result. */
export async function readFn<T = unknown>(name: string, ...args: (string | number | boolean | null)[]): Promise<T> {
  if (!READ_FNS.has(name)) throw new Error(`Unknown metric function ${name}`);
  const bad = args.findIndex((a) => a === undefined);
  if (bad >= 0) throw new Error(`readFn(${name}): argument ${bad + 1} is undefined. Open /api/health to check the database setup.`);
  const ph = args.map((_, i) => `$${i + 1}`).join(",");
  const rows = await sql.unsafe(`SELECT ${name}(${ph}) AS v`, args as never[]);
  return rows[0].v as T;
}

const WRITE_FNS = new Set([
  "app_set_opportunity_stage", "app_create_opportunity", "app_set_qualification", "app_create_task",
  "app_update_task", "app_set_campaign_plan", "app_create_invoice", "app_record_payment", "app_reset_to_source",
  "app_void_invoice", "app_create_campaign", "app_upsert_budget_line", "app_set_team_member", "app_set_allocation",
  "app_set_invoice_promise", "app_set_opportunity_tier", "app_save_plan_settings",
]);

/** Call a whitelisted write function with named arguments (Postgres `p_name => $n` syntax). */
export async function writeFn<T = unknown>(name: string, args: Record<string, unknown> = {}): Promise<T> {
  if (!WRITE_FNS.has(name)) throw new Error(`Unknown write function ${name}`);
  const keys = Object.keys(args).filter((k) => args[k] !== undefined);
  const params = keys.map((k, i) => `p_${k} => $${i + 1}`).join(", ");
  // Objects are passed as-is: the driver JSON-encodes values bound to jsonb parameters.
  const values = keys.map((k) => args[k]);
  const rows = await sql.unsafe(`SELECT ${name}(${params}) AS v`, values as never[]);
  return rows[0].v as T;
}

export type EventInfo = { event_name: string; history_start: string; history_end: string; event_starts_at: Date };

/** The event row anchors every page. Fail with a precise message instead of passing undefined downstream. */
export async function eventInfo(): Promise<EventInfo> {
  const r = await sql`SELECT event_name, to_char(history_start,'YYYY-MM-DD') AS history_start,
    to_char(history_end,'YYYY-MM-DD') AS history_end, event_starts_at FROM event LIMIT 1`;
  const ev = r[0] as EventInfo | undefined;
  if (!ev) throw new Error("The event table is empty: run db/supabase_setup.sql in the Supabase SQL editor.");
  if (!ev.history_start || !ev.history_end || !ev.event_starts_at)
    throw new Error(`The event row is incomplete (got ${JSON.stringify(ev)}). Re-run db/supabase_setup.sql.`);
  return ev;
}

/** Where the app opens: mid-campaign (14 Mar 2025, 29 days before the festival), when there are live deals and decisions.
 *  Override with DEFAULT_AS_OF; always clamped to the dates the records cover. */
export const DEFAULT_REPLAY_DATE = "2025-03-14";
export async function defaultAsOf(): Promise<string> {
  const ev = await eventInfo();
  const want = process.env.DEFAULT_AS_OF || DEFAULT_REPLAY_DATE;
  if (want < ev.history_start) return ev.history_start;
  if (want > ev.history_end) return ev.history_end;
  return want;
}

export async function team() {
  return (await sql`SELECT owner_id, owner_name, role FROM team ORDER BY owner_name`) as unknown as {
    owner_id: string; owner_name: string; role: string | null;
  }[];
}
