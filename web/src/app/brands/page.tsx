import { readFn, sql, team as getTeam } from "@/lib/db";
import { resolveAsOf, type SearchParams } from "@/lib/asof";
import { day } from "@/lib/format";
import type { Unworked } from "@/lib/types";
import { ChannelTag, PageHeader } from "@/components/bits";
import { CreateOppDialog, QualificationDialog, TaskDialog } from "@/components/forms";

export default async function Brands({ searchParams }: { searchParams: SearchParams }) {
  const asOf = await resolveAsOf(searchParams);
  const [rows, team, campaigns] = await Promise.all([
    readFn<Unworked[]>("unworked_qualified", asOf),
    getTeam(),
    sql`SELECT sponsor_campaign_id, campaign_name FROM sponsor_campaigns ORDER BY sponsor_campaign_id` as unknown as Promise<{ sponsor_campaign_id: string; campaign_name: string }[]>,
  ]);
  const overdue = rows.filter((r) => r.overdue);
  const warm = rows.filter((r) => r.channel_group === "warm");

  return (
    <>
      <PageHeader
        title="Brands to work"
        intro={<>Brands that are qualified but have no deal yet. Every won warm brand got a deal within 4 days of qualifying, so anything older is overdue. {rows.length} brands here, {warm.length} from warm channels, {overdue.length} overdue.</>}
      />
      <div className="panel overflow-x-auto">
        <table className="data">
          <thead>
            <tr><th>Brand</th><th>Came from</th><th>Brand owner</th><th>Qualified on</th><th className="num">Days waiting</th><th>Follow-up</th><th></th></tr>
          </thead>
          <tbody>
            {rows.map((r) => (
              <tr key={r.brand_id}>
                <td><div className="font-medium">{r.brand_name}</div><div className="text-xs text-muted">{r.industry}</div></td>
                <td>{r.campaign_name} <ChannelTag group={r.channel_group} /></td>
                <td>{r.brand_owner}</td>
                <td>{day(r.qualified_at)}</td>
                <td className={`num font-semibold ${r.overdue ? "text-brick" : ""}`}>{Math.floor(r.days_since_qualified)}</td>
                <td className="text-sm">{r.open_tasks > 0 ? `${r.open_tasks} open task${r.open_tasks > 1 ? "s" : ""}` : <span className="text-muted">None</span>}</td>
                <td className="whitespace-nowrap">
                  <div className="flex gap-1">
                    <CreateOppDialog brand={r} campaigns={campaigns} team={team} asOf={asOf} />
                    <TaskDialog team={team} asOf={asOf} trigger="Add task"
                      defaults={{ title: `Send proposal to ${r.brand_name}`, related_type: "brand", related_id: r.brand_id, priority: r.channel_group === "warm" ? "high" : "medium" }} />
                    <QualificationDialog brand={r} asOf={asOf} />
                  </div>
                </td>
              </tr>
            ))}
            {rows.length === 0 && <tr><td colSpan={7} className="py-8 text-center text-muted">Every qualified brand has a deal at this date.</td></tr>}
          </tbody>
        </table>
      </div>
    </>
  );
}
