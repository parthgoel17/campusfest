import Link from "next/link";
import { readFn, eventInfo } from "@/lib/db";
import { resolveAsOf, type SearchParams } from "@/lib/asof";
import { rupees, num, pct, day } from "@/lib/format";
import type { CashSummary, Kpis, PipelineRow, TimePoint, Unworked } from "@/lib/types";
import { CashRiver } from "@/components/CashRiver";
import { PaceChart } from "@/components/PaceChart";
import { PageHeader, Stat } from "@/components/bits";

type Breakdown = { key: string; opportunities: number; confirmed: number; open: number; lost_or_withdrawn: number; confirmed_cash_value_inr: number; open_pipeline_value_inr: number };

export default async function Overview({ searchParams }: { searchParams: SearchParams }) {
  const asOf = await resolveAsOf(searchParams);
  const ev = await eventInfo();
  const [k, cash, series, unworked, pipe, channels, tasks] = await Promise.all([
    readFn<Kpis>("kpis", asOf),
    readFn<CashSummary>("cash_summary", asOf),
    readFn<TimePoint[]>("timeseries", ev.history_start, asOf, 7),
    readFn<Unworked[]>("unworked_qualified", asOf),
    readFn<PipelineRow[]>("pipeline", asOf),
    readFn<Breakdown[]>("breakdown", asOf, "channel_group"),
    readFn<{ open: number; overdue: number }>("task_summary", asOf),
  ]);
  const q = `?asOf=${asOf}`;
  const stalled = pipe.filter((p) => p.alert === "stalled");
  const atRisk = pipe.filter((p) => p.alert === "at_risk");
  const overdueBrands = unworked.filter((u) => u.overdue);
  const warmOverdue = overdueBrands.filter((u) => u.channel_group === "warm");

  const attention = [
    overdueBrands.length > 0 && {
      href: `/brands${q}`, n: overdueBrands.length,
      text: `qualified ${overdueBrands.length === 1 ? "brand has" : "brands have"} no opportunity after 4+ days`,
      detail: `${warmOverdue.length} came through warm channels, where opportunities convert to confirmed deals most often. Every won warm brand got an opportunity within 4 days.`,
    },
    stalled.length > 0 && {
      href: `/pipeline${q}&alert=stalled`, n: stalled.length,
      text: `open ${stalled.length === 1 ? "deal is" : "deals are"} stalled`,
      detail: `${rupees(stalled.reduce((s, p) => s + p.proposed_value_inr, 0), { compact: true })} proposed. ${stalled.filter((p) => p.channel_group === "cold").length} are from cold channels. Requalify or close them so they stop consuming closer time.`,
    },
    atRisk.length > 0 && {
      href: `/pipeline${q}&alert=at_risk`, n: atRisk.length,
      text: `${atRisk.length === 1 ? "deal has" : "deals have"} been in a stage longer than any won deal`,
      detail: "Check for a dated next step with the sponsor.",
    },
    cash.deals_without_invoice > 0 && {
      href: `/cash${q}`, n: cash.deals_without_invoice,
      text: `confirmed cash ${cash.deals_without_invoice === 1 ? "deal has" : "deals have"} no invoice`,
      detail: `${rupees(cash.uninvoiced_confirmed_inr, { compact: true })} that cannot arrive before the festival until it is invoiced.`,
    },
    tasks.overdue > 0 && { href: `/tasks${q}`, n: tasks.overdue, text: `${tasks.overdue === 1 ? "task is" : "tasks are"} overdue`, detail: "" },
  ].filter(Boolean) as { href: string; n: number; text: string; detail: string }[];

  return (
    <>
      <PageHeader
        title="Overview"
        intro={<>Snapshot at the end of {day(asOf)} (IST). Target plan in force: {k.target_version ?? "none yet"}.</>}
      />

      <div className="mb-5 grid grid-cols-2 gap-3 lg:grid-cols-5">
        <Stat label="Qualified brands" value={num(k.qualified_brands)}
          sub={k.qualified_brands_goal != null ? `Goal ${k.qualified_brands_goal}, ${k.qualified_brands_vs_goal! >= 0 ? `${k.qualified_brands_vs_goal} ahead` : `${-k.qualified_brands_vs_goal!} short`}` : "No target yet"}
          tone={k.qualified_brands_vs_goal != null ? (k.qualified_brands_vs_goal >= 0 ? "good" : "bad") : undefined} />
        <Stat label="Confirmed partnerships" value={num(k.confirmed_partnerships)}
          sub={k.confirmed_partnerships_goal != null ? `Goal ${k.confirmed_partnerships_goal}, ${k.confirmed_partnerships_vs_goal! >= 0 ? `${k.confirmed_partnerships_vs_goal} ahead` : `${-k.confirmed_partnerships_vs_goal!} short`}` : "No target yet"}
          tone={k.confirmed_partnerships_vs_goal != null ? (k.confirmed_partnerships_vs_goal >= 0 ? "good" : "bad") : undefined} />
        <Stat label="Confirmed cash value" value={rupees(k.confirmed_cash_value_inr, { compact: true })}
          sub={`${k.confirmed_cash_partnerships} cash deals, plus ${rupees(k.confirmed_in_kind_value_inr, { compact: true })} in-kind`} tone="money" />
        <Stat label="Open pipeline" value={rupees(k.open_pipeline_value_inr, { compact: true })}
          sub={`${k.open_opportunities} deals, ${stalled.length} stalled`} />
        <Stat label="Cash before the festival" value={k.cash_collected_inr == null ? "Unknown" : rupees(k.cash_collected_inr, { compact: true })}
          sub={k.cash_collected_inr == null ? "No receipts in the source data"
            : `${rupees(k.cash_collected_before_festival_recorded_inr, { compact: true })} recorded, ${rupees(k.cash_collected_before_festival_simulated_inr, { compact: true })} simulated${k.cash_collected_after_festival_inr ? `; ${rupees(k.cash_collected_after_festival_inr, { compact: true })} arrived after` : ""}`} />
      </div>

      <div className="mb-5"><CashRiver k={k} cash={cash} /></div>

      <div className="grid gap-5 xl:grid-cols-[1.3fr_1fr]">
        <section className="panel p-5" aria-labelledby="attn-h">
          <h2 id="attn-h" className="mb-3">Needs attention</h2>
          {attention.length === 0 ? (
            <p className="text-muted">Nothing is overdue at this date. Check the pipeline for deals without a next step.</p>
          ) : (
            <ul className="flex flex-col divide-y divide-line">
              {attention.map((a) => (
                <li key={a.href + a.text} className="py-3 first:pt-0 last:pb-0">
                  <Link prefetch={false} href={a.href} className="group flex gap-3">
                    <span className="min-w-10 text-2xl font-bold text-brick">{a.n}</span>
                    <span>
                      <span className="font-semibold group-hover:underline">{a.text}</span>
                      {a.detail && <span className="block text-sm text-muted">{a.detail}</span>}
                    </span>
                  </Link>
                </li>
              ))}
            </ul>
          )}
        </section>

        <section className="panel p-5" aria-labelledby="ch-h">
          <h2 id="ch-h" className="mb-1">Warm vs cold channels</h2>
          <p className="mb-3 text-sm text-muted">Warm = introductions and inbound form. Cold = email and LinkedIn.</p>
          <table className="data">
            <thead><tr><th>Channel</th><th className="num">Deals</th><th className="num">Confirmed</th><th className="num">Lost</th><th className="num">Cash confirmed</th><th className="num">Open pipeline</th></tr></thead>
            <tbody>
              {channels.map((c) => (
                <tr key={c.key}>
                  <td className="font-medium capitalize">{c.key}</td>
                  <td className="num">{c.opportunities}</td>
                  <td className="num">{c.confirmed} <span className="text-muted">({pct(c.opportunities ? c.confirmed / c.opportunities : null)})</span></td>
                  <td className="num">{c.lost_or_withdrawn}</td>
                  <td className="num">{rupees(c.confirmed_cash_value_inr, { compact: true })}</td>
                  <td className="num">{rupees(c.open_pipeline_value_inr, { compact: true })}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </section>
      </div>

      <section className="panel mt-5 p-5" aria-labelledby="pace-h">
        <h2 id="pace-h" className="mb-1">Pace against target</h2>
        <p className="mb-3 text-sm text-muted">Weekly snapshots. Dashed lines show the target in force on each date; the plan was revised on 15 March.</p>
        <PaceChart data={series} />
      </section>
    </>
  );
}
