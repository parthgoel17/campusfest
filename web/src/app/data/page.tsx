import { readFn, sql } from "@/lib/db";
import { PageHeader } from "@/components/bits";
import { ResetButton } from "@/components/forms";

type Coverage = { not_in_source: Record<string, string>; available: string[] };
type DQ = { id: number; stage: string; table_name: string; check_name: string; severity: string; record_id: string | null; detail: string };
type Act = { id: number; at: string; actor: string; action: string; entity_type: string | null; entity_id: string | null; detail: unknown };

export default async function DataPage() {
  const [cov, dq, acts, counts] = await Promise.all([
    readFn<Coverage>("data_coverage"),
    sql`SELECT * FROM data_quality_log WHERE severity <> 'info' OR check_name <> 'import_retry_dedup' OR detail NOT LIKE '%exact_duplicates_removed=0%' ORDER BY id` as unknown as Promise<DQ[]>,
    sql`SELECT * FROM activity_log ORDER BY id DESC LIMIT 40` as unknown as Promise<Act[]>,
    sql`SELECT (SELECT count(*) FROM opportunity_history WHERE source='app')::int AS edits,
               (SELECT count(*) FROM tasks)::int AS tasks, (SELECT count(*) FROM invoices)::int AS invoices` as unknown as Promise<{ edits: number; tasks: number; invoices: number }[]>,
  ]);

  return (
    <>
      <PageHeader title="Data & audit" intro="What the source data can and cannot answer, how it was cleaned, and every change made in the app." />
      <div className="grid gap-5 xl:grid-cols-2">
        <section className="panel p-5" aria-labelledby="cov-h">
          <h2 id="cov-h" className="mb-2">Not in the source data</h2>
          <dl className="flex flex-col gap-2 text-sm">
            {Object.entries(cov.not_in_source).map(([k, v]) => (
              <div key={k}><dt className="font-semibold capitalize">{k.replaceAll("_", " ")}</dt><dd className="text-muted">{v}</dd></div>
            ))}
          </dl>
          <h3 className="mb-1 mt-4">Available</h3>
          <p className="text-sm text-muted">{cov.available.join("; ")}.</p>
        </section>

        <section className="panel p-5" aria-labelledby="dq-h">
          <h2 id="dq-h" className="mb-2">Cleaning and validation</h2>
          <ul className="flex flex-col gap-1.5 text-sm">
            {dq.map((d) => (
              <li key={d.id}>
                <span className={`font-medium ${d.severity === "error" ? "text-brick" : d.severity === "warning" ? "text-amber" : ""}`}>{d.table_name}</span>{" "}
                <span className="text-muted">{d.check_name.replaceAll("_", " ")}{d.record_id ? ` (${d.record_id})` : ""}: {d.detail}</span>
              </li>
            ))}
          </ul>
        </section>
      </div>

      <section className="panel mt-5 p-5" aria-labelledby="act-h">
        <div className="mb-3 flex flex-wrap items-center justify-between gap-3">
          <div>
            <h2 id="act-h">Changes made in the app</h2>
            <p className="text-sm text-muted">{counts[0].edits} deal versions, {counts[0].tasks} tasks and {counts[0].invoices} invoices entered so far. Source records are never modified. Reset also restores campaign decisions and budgets, the budget plan and team hours.</p>
          </div>
          <ResetButton />
        </div>
        <table className="data">
          <thead><tr><th>When</th><th>Who</th><th>Action</th><th>Record</th></tr></thead>
          <tbody>
            {acts.map((a) => (
              <tr key={a.id}>
                <td className="whitespace-nowrap text-sm">{new Date(a.at).toLocaleString("en-IN", { timeZone: "Asia/Kolkata", day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" })}</td>
                <td>{a.actor}</td>
                <td>{a.action.replaceAll("_", " ")}</td>
                <td className="text-sm text-muted">{a.entity_type ? `${a.entity_type} ${a.entity_id}` : "—"}</td>
              </tr>
            ))}
            {acts.length === 0 && <tr><td colSpan={4} className="py-6 text-center text-muted">No changes yet.</td></tr>}
          </tbody>
        </table>
      </section>
    </>
  );
}
