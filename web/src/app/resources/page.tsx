import { readFn, sql } from "@/lib/db";
import { rupees } from "@/lib/format";
import type { Resources } from "@/lib/types";
import { PageHeader, Stat } from "@/components/bits";
import { AllocationDialog, BudgetLineDialog, TeamMemberDialog } from "@/components/forms";

export default async function ResourcesPage() {
  const [r, strategies] = await Promise.all([
    readFn<Resources>("resource_summary"),
    sql`SELECT strategy_id, name FROM strategies ORDER BY sort_order` as unknown as Promise<{ strategy_id: string; name: string }[]>,
  ]);
  const used = r.committed_inr + r.spent_inr;
  const allocBy = (owner: string) => Object.fromEntries(r.allocations.filter((a) => a.owner_id === owner).map((a) => [a.strategy_id, Number(a.hours_per_week)]));
  const totalHours = r.hours_available_per_week;

  return (
    <>
      <PageHeader title="Budget & team"
        intro="Where the acquisition budget and the team's weekly hours go, by strategy. These are planning inputs entered here; the source data has no costs or hours." />

      <div className="mb-5 grid grid-cols-2 gap-3 lg:grid-cols-5">
        <Stat label="Approved budget" value={rupees(r.approved_budget_inr)} />
        <Stat label="Planned" value={rupees(r.planned_inr)} sub={r.unallocated_inr >= 0 ? `${rupees(r.unallocated_inr)} not yet allocated` : `${rupees(-r.unallocated_inr)} over the approved budget`} tone={r.unallocated_inr < 0 ? "bad" : undefined} />
        <Stat label="Committed" value={rupees(r.committed_inr)} sub="Agreed, not yet paid" />
        <Stat label="Spent" value={rupees(r.spent_inr)} />
        <Stat label="Still available" value={rupees(r.available_inr)} sub={`${Math.round((100 * used) / Math.max(1, r.approved_budget_inr))}% of the budget used`} tone={r.available_inr < 0 ? "bad" : "good"} />
      </div>

      <div className="grid gap-5 xl:grid-cols-[1.4fr_1fr]">
        <section className="panel overflow-x-auto" aria-labelledby="lines-h">
          <div className="flex items-center justify-between px-5 pt-4">
            <h2 id="lines-h">Budget lines</h2>
            <BudgetLineDialog strategies={strategies} />
          </div>
          <table className="data mt-2">
            <thead><tr><th>Line</th><th>Strategy</th><th className="num">Planned</th><th className="num">Committed</th><th className="num">Spent</th><th></th></tr></thead>
            <tbody>
              {r.lines.map((l) => {
                const over = l.committed_inr + l.spent_inr > l.planned_inr;
                return (
                  <tr key={l.line_id}>
                    <td><div className="font-medium">{l.category}</div>{l.note && <div className="text-xs text-muted">{l.note}</div>}</td>
                    <td className="text-sm">{l.strategy_id ? `${l.strategy_id} ${l.strategy_name}` : <span className="text-muted">Shared</span>}</td>
                    <td className="num">{rupees(l.planned_inr)}</td>
                    <td className="num">{rupees(l.committed_inr)}</td>
                    <td className={`num ${over ? "font-semibold text-brick" : ""}`}>{rupees(l.spent_inr)}</td>
                    <td><BudgetLineDialog line={l} strategies={strategies} /></td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </section>

        <section className="panel overflow-x-auto" aria-labelledby="strat-h">
          <h2 id="strat-h" className="px-5 pt-4">By strategy</h2>
          <table className="data mt-2">
            <thead><tr><th>Strategy</th><th className="num">Budget planned</th><th className="num">Used</th><th className="num">Hours / week</th></tr></thead>
            <tbody>
              {r.by_strategy.map((s) => (
                <tr key={s.strategy_id}>
                  <td><span className="font-medium">{s.strategy_id}</span> {s.name}</td>
                  <td className="num">{rupees(s.planned_inr)}</td>
                  <td className="num">{rupees(s.committed_inr + s.spent_inr)}</td>
                  <td className="num">{Number(s.hours_per_week)} <span className="text-muted">({totalHours ? Math.round((100 * Number(s.hours_per_week)) / totalHours) : 0}%)</span></td>
                </tr>
              ))}
            </tbody>
          </table>
        </section>
      </div>

      <section className="panel mt-5 overflow-x-auto" aria-labelledby="team-h">
        <div className="flex flex-wrap items-center justify-between gap-2 px-5 pt-4">
          <div>
            <h2 id="team-h">Team hours</h2>
            <p className="text-sm text-muted">{r.hours_allocated_per_week} of {r.hours_available_per_week} hours a week allocated. Defaults assume 10 hours a week per student; change them to your team&apos;s real availability.</p>
          </div>
          <TeamMemberDialog />
        </div>
        <table className="data mt-2">
          <thead>
            <tr>
              <th>Person</th><th className="num">Available</th><th className="num">Allocated</th>
              {strategies.map((s) => <th key={s.strategy_id} className="num" title={s.name}>{s.strategy_id}</th>)}
              <th></th>
            </tr>
          </thead>
          <tbody>
            {r.team.map((t) => {
              const a = allocBy(t.owner_id);
              return (
                <tr key={t.owner_id}>
                  <td><div className="font-medium">{t.owner_name}{t.source === "plan" && <span className="ml-2 rounded-full bg-amber-soft px-2 py-0.5 text-xs font-semibold text-amber">Planned recruit</span>}{t.source === "historical" && <span className="ml-2 text-xs text-muted">2025 owner</span>}</div>{t.role && <div className="max-w-80 text-xs text-muted">{t.role}</div>}</td>
                  <td className="num">{Number(t.hours_per_week)}</td>
                  <td className={`num ${t.over_allocated ? "font-semibold text-brick" : ""}`}>{Number(t.allocated)}{t.over_allocated && <div className="text-xs">Over capacity</div>}</td>
                  {strategies.map((s) => <td key={s.strategy_id} className="num">{a[s.strategy_id] ?? "—"}</td>)}
                  <td className="whitespace-nowrap">
                    <div className="flex gap-1">
                      <AllocationDialog member={{ ...t, hours_per_week: Number(t.hours_per_week) }} strategies={strategies} current={a} />
                      <TeamMemberDialog member={{ ...t, hours_per_week: Number(t.hours_per_week) }} />
                    </div>
                  </td>
                </tr>
              );
            })}
          </tbody>
        </table>
        <p className="px-5 pb-4 pt-2 text-xs text-muted">{strategies.map((s) => `${s.strategy_id} ${s.name}`).join(". ")}.</p>
      </section>
    </>
  );
}
