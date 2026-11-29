import Link from "next/link";
import { readFn, team as getTeam } from "@/lib/db";
import { first, resolveAsOf, type SearchParams } from "@/lib/asof";
import { day, rupees } from "@/lib/format";
import type { PipelineRow } from "@/lib/types";
import { AlertChip, ChannelTag, PageHeader, SourceTag, StagePill } from "@/components/bits";
import { StageDialog, TaskDialog, TierDialog } from "@/components/forms";
import { PackageFill, type PackageFillData } from "@/components/PackageFill";

const ORDER = { stalled: 0, at_risk: 1, on_track: 2, closed: 3 } as const;

export default async function Pipeline({ searchParams }: { searchParams: SearchParams }) {
  const sp = await searchParams;
  const asOf = await resolveAsOf(searchParams);
  const [rows, team, fill] = await Promise.all([readFn<PipelineRow[]>("pipeline", asOf), getTeam(), readFn<PackageFillData>("package_fill", asOf)]);
  const tierOf = new Map(fill.deals.map((d) => [d.opportunity_id, d]));
  const tierLabel = new Map(fill.tiers.map((t) => [t.tier_id, t.label]));
  const alert = first(sp, "alert");
  const channel = first(sp, "channel");
  const view = first(sp, "view") ?? "open";

  const filtered = rows
    .filter((r) => (view === "open" ? r.alert !== "closed" : view === "closed" ? r.alert === "closed" : true))
    .filter((r) => (alert ? r.alert === alert : true))
    .filter((r) => (channel ? r.channel_group === channel : true))
    .sort((a, b) => ORDER[a.alert] - ORDER[b.alert] || b.days_in_stage - a.days_in_stage);

  const link = (patch: Record<string, string | undefined>) => {
    const q = new URLSearchParams();
    const merged = { asOf, view, alert, channel, ...patch };
    Object.entries(merged).forEach(([k, v]) => v && q.set(k, v));
    return `/pipeline?${q.toString()}`;
  };
  const count = (a: string) => rows.filter((r) => r.alert === a).length;
  const chip = (active: boolean) => `rounded-full border px-3 py-1 text-sm ${active ? "border-ink bg-ink text-white" : "border-line bg-white hover:border-ink-2"}`;

  return (
    <>
      <PageHeader
        title="Pipeline"
        intro="Every deal at this date with an alert state. At risk means longer in a stage than any won deal took. Stalled means the brand went dormant or unqualified, nothing moved for 14 days, or there is not enough time left to close."
      />
      <PackageFill data={fill} />
      <div className="mb-4 flex flex-wrap items-center gap-2">
        {[["open", "Open"], ["closed", "Closed"], ["all", "All"]].map(([v, l]) => (
          <Link prefetch={false} key={v} href={link({ view: v, alert: undefined })} className={chip(view === v)}>{l}</Link>
        ))}
        <span className="mx-2 h-5 w-px bg-line" aria-hidden />
        {[["stalled", "Stalled"], ["at_risk", "At risk"], ["on_track", "On track"]].map(([v, l]) => (
          <Link prefetch={false} key={v} href={link({ alert: alert === v ? undefined : v, view: "open" })} className={chip(alert === v)}>{l} ({count(v)})</Link>
        ))}
        <span className="mx-2 h-5 w-px bg-line" aria-hidden />
        {[["warm", "Warm"], ["cold", "Cold"]].map(([v, l]) => (
          <Link prefetch={false} key={v} href={link({ channel: channel === v ? undefined : v })} className={chip(channel === v)}>{l}</Link>
        ))}
      </div>

      <div className="panel overflow-x-auto">
        <table className="data">
          <thead>
            <tr><th>Deal</th><th>Stage</th><th className="num">Value</th><th>Owner</th><th className="num">Days in stage</th><th>Status</th><th>Next step</th><th></th></tr>
          </thead>
          <tbody>
            {filtered.map((r) => (
              <tr key={r.opportunity_id}>
                <td>
                  <div className="font-medium">{r.brand_name}<SourceTag source={r.version_source} /></div>
                  <div className="text-xs text-muted">{r.opportunity_id}, {r.campaign_name} <ChannelTag group={r.channel_group} /></div>
                </td>
                <td><StagePill stage={r.stage} /><div className="text-xs text-muted">since {day(r.stage_since, true)}</div></td>
                <td className="num">{rupees(r.stage === "partner_confirmed" ? r.confirmed_value_inr : r.proposed_value_inr)}<div className="text-xs text-muted">{r.support_type === "in_kind" ? "In-kind" : (() => {
                  const t = tierOf.get(r.opportunity_id);
                  if (!t) return "Cash";
                  return t.tier ? `${tierLabel.get(t.tier)}${t.tier_set ? "" : ", inferred"}` : "Cash, no package";
                })()}</div></td>
                <td>{r.owner_name}</td>
                <td className="num">{r.alert === "closed" ? "—" : Math.floor(r.days_in_stage)}</td>
                <td className="max-w-64">
                  <AlertChip alert={r.alert} />
                  {r.alert_reasons.length > 0 && <ul className="mt-1 text-xs text-muted">{r.alert_reasons.map((x) => <li key={x}>{x}</li>)}</ul>}
                </td>
                <td className="text-sm">{r.open_tasks > 0 ? <>{r.open_tasks} open task{r.open_tasks > 1 ? "s" : ""}<div className="text-xs text-muted">next due {day(r.next_task_due, true)}</div></> : r.alert === "closed" ? "" : <span className="text-brick">None set</span>}</td>
                <td className="whitespace-nowrap">
                  <div className="flex gap-1">
                    <StageDialog opp={r} asOf={asOf} />
                    {r.support_type === "cash" && r.alert !== "closed" || r.stage === "partner_confirmed" && r.support_type === "cash"
                      ? <TierDialog opp={r} tiers={fill.tiers} current={tierOf.get(r.opportunity_id)?.tier ?? null} inferred={!tierOf.get(r.opportunity_id)?.tier_set} /> : null}
                    <TaskDialog team={team} asOf={asOf} defaults={{ title: `Next step with ${r.brand_name}`, related_type: "opportunity", related_id: r.opportunity_id, owner_id: r.owner_id }} />
                  </div>
                </td>
              </tr>
            ))}
            {filtered.length === 0 && <tr><td colSpan={8} className="py-8 text-center text-muted">No deals match these filters at this date.</td></tr>}
          </tbody>
        </table>
      </div>
    </>
  );
}
