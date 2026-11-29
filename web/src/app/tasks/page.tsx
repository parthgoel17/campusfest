import Link from "next/link";
import { sql, team as getTeam } from "@/lib/db";
import { first, resolveAsOf, type SearchParams } from "@/lib/asof";
import { day } from "@/lib/format";
import type { Task } from "@/lib/types";
import { PageHeader } from "@/components/bits";
import { TaskDialog, TaskStatus } from "@/components/forms";

const ORIGIN = { copilot: "From copilot", alert: "From alert", manual: "Added by hand", example: "Example" } as const;

export default async function Tasks({ searchParams }: { searchParams: SearchParams }) {
  const sp = await searchParams;
  const asOf = await resolveAsOf(searchParams);
  const show = first(sp, "show") ?? "open";
  const team = await getTeam();
  const tasks = (await sql`
    SELECT t.*, to_char(t.due_date,'YYYY-MM-DD') AS due_date, tm.owner_name
    FROM tasks t LEFT JOIN team tm ON tm.owner_id = t.owner_id
    WHERE (${show} = 'all' OR t.status IN ('todo','in_progress'))
    ORDER BY (t.status IN ('done','cancelled')), t.due_date NULLS LAST, CASE t.priority WHEN 'high' THEN 0 WHEN 'medium' THEN 1 ELSE 2 END, t.task_id`) as unknown as Task[];

  const chip = (active: boolean) => `rounded-full border px-3 py-1 text-sm ${active ? "border-ink bg-ink text-white" : "border-line bg-white"}`;

  return (
    <>
      <PageHeader title="Tasks" intro="Action items for the team. Tasks proposed by the copilot are only created after you confirm them, and keep the evidence they were based on."
        actions={<TaskDialog team={team} asOf={asOf} trigger="New task" triggerClass="btn btn-primary" />} />
      <div className="mb-4 flex gap-2">
        <Link prefetch={false} href={`/tasks?asOf=${asOf}&show=open`} className={chip(show === "open")}>Open</Link>
        <Link prefetch={false} href={`/tasks?asOf=${asOf}&show=all`} className={chip(show === "all")}>All</Link>
      </div>
      <div className="panel overflow-x-auto">
        <table className="data">
          <thead><tr><th>Task</th><th>Linked to</th><th>Owner</th><th>Due</th><th>Priority</th><th>Source</th><th>Status</th></tr></thead>
          <tbody>
            {tasks.map((t) => {
              const overdue = t.due_date && t.due_date < asOf && (t.status === "todo" || t.status === "in_progress");
              return (
                <tr key={t.task_id}>
                  <td className="max-w-96">
                    <div className="font-medium">{t.title}</div>
                    {t.description && <div className="text-sm text-muted">{t.description}</div>}
                    {t.evidence && <div className="mt-1 text-xs text-muted">Evidence: {t.evidence}</div>}
                  </td>
                  <td className="text-sm">{t.related_type ? `${({ opportunity: "Deal", brand: "Brand", campaign: "Campaign", strategy: "Strategy", invoice: "Invoice" } as Record<string, string>)[t.related_type] ?? t.related_type} ${t.related_id}` : "—"}</td>
                  <td>{t.owner_name ?? <span className="text-muted">Unassigned</span>}</td>
                  <td className={overdue ? "font-semibold text-brick" : ""}>{day(t.due_date, true)}{overdue && <div className="text-xs">Overdue</div>}</td>
                  <td className="capitalize">{t.priority}</td>
                  <td className="text-sm">{ORIGIN[t.origin]}</td>
                  <td><TaskStatus id={t.task_id} status={t.status} /></td>
                </tr>
              );
            })}
            {tasks.length === 0 && <tr><td colSpan={7} className="py-8 text-center text-muted">No open tasks. Add one, or ask the copilot what needs doing.</td></tr>}
          </tbody>
        </table>
      </div>
    </>
  );
}
