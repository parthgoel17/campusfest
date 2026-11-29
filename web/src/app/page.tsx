import Link from "next/link";
import { readFn, eventInfo } from "@/lib/db";
import { resolveAsOf, type SearchParams } from "@/lib/asof";
import { rupees, num, pct, day } from "@/lib/format";
import type { CashSummary, Kpis, PipelineRow, TimePoint, Unworked } from "@/lib/types";
import { CashRiver } from "@/components/CashRiver";
import { PaceChart } from "@/components/PaceChart";
import { PageHeader, Stat } from "@/components/bits";
import { StartHere } from "@/components/StartHere";
import { AskLink } from "@/components/AskLink";

type Breakdown = { key: string; opportunities: number; confirmed: number; open: number; lost_or_withdrawn: number; confirmed_cash_value_inr: number; open_pipeline_value_inr: number };
type Action = { n: number; text: string; detail: string; href: string; cta: string; ask: string };

export default async function Today({ searchParams }: { searchParams: SearchParams }) {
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
  const recorded = cash.collected_before_festival_recorded_inr + cash.collected_before_festival_simulated_inr;

  const actions = ([
    overdueBrands.length > 0 && {
      n: overdueBrands.length, text: `qualified ${overdueBrands.length === 1 ? "brand is" : "brands are"} waiting for a deal`,
      detail: `${warmOverdue.length} are warm, where 24 of 25 deals were won in 2025.`,
      href: `/brands${q}`, cta: "Work them", ask: "Which waiting brands should we work first, and why? Create tasks for the top three.",
    },
    cash.deals_without_invoice > 0 && {
      n: cash.deals_without_invoice, text: `confirmed ${cash.deals_without_invoice === 1 ? "deal has" : "deals have"} no invoice`,
      detail: `${rupees(cash.uninvoiced_confirmed_inr, { compact: true })} can't be paid before the festival until it is invoiced.`,
      href: `/cash${q}`, cta: "Invoice them", ask: "Which confirmed deals still need an invoice, and which matter most for cash before the festival?",
    },
    stalled.length > 0 && {
      n: stalled.length, text: `open ${stalled.length === 1 ? "deal is" : "deals are"} stalled`,
      detail: `${rupees(stalled.reduce((s, p) => s + p.proposed_value_inr, 0), { compact: true })} proposed, ${stalled.filter((p) => p.channel_group === "cold").length} from cold outreach. Requalify or close them.`,
      href: `/pipeline${q}&alert=stalled`, cta: "Review them", ask: "Which stalled deals are worth reviving, and which should we close?",
    },
    atRisk.length > 0 && {
      n: atRisk.length, text: `${atRisk.length === 1 ? "deal has" : "deals have"} sat in a stage longer than any won deal`,
      detail: "Each needs a dated next step with the sponsor.", href: `/pipeline${q}&alert=at_risk`, cta: "See them",
      ask: "Which deals are at risk, and what is the next step for each?",
    },
    tasks.overdue > 0 && { n: tasks.overdue, text: `${tasks.overdue === 1 ? "task is" : "tasks are"} overdue`, detail: "",
      href: `/tasks${q}`, cta: "Open tasks", ask: "Which tasks are overdue, and who owns them?" },
  ].filter(Boolean) as Action[]).slice(0, 4);

  return (
    <>
      <PageHeader title="Today" intro={<>The campaign as it stood at the end of {day(asOf)}. Goal: sponsorship cash in hand before the festival opens.</>} />

      <StartHere q={q} />

      <div className="mb-5 grid gap-3 xl:grid-cols-[2.2fr_1fr_1fr_1fr]">
        <section className="panel px-5 py-4" aria-labelledby="goal-h">
          <h2 id="goal-h" className="text-sm font-medium text-muted">Cash before the festival</h2>
          <div className="mt-1 flex flex-wrap items-end gap-x-5 gap-y-2">
            <div><div className="text-2xl font-bold">{rupees(k.confirmed_cash_value_inr, { compact: true })}</div><div className="text-sm text-muted">confirmed, {k.confirmed_cash_partnerships} deals</div></div>
            <div aria-hidden className="pb-6 text-muted">→</div>
            <div><div className="text-2xl font-bold">{rupees(cash.invoiced_inr, { compact: true })}</div><div className="text-sm text-muted">invoiced</div></div>
            <div aria-hidden className="pb-6 text-muted">→</div>
            <div><div className={`text-2xl font-bold ${recorded > 0 ? "text-teal" : ""}`}>{rupees(recorded, { compact: true })}</div><div className="text-sm text-muted">collected</div></div>
          </div>
          <p className="mt-2 text-sm text-muted">
            {cash.any_payment_records
              ? "Collected counts payments recorded in this app before the festival."
              : "2025's records hold no payments, so collection starts at zero here. Invoice deals and record payments on Cash."}
            {" "}<Link prefetch={false} href={`/plan${q}`} className="underline">See the forecast</Link>.
          </p>
        </section>
        <Stat label="Qualified brands" value={num(k.qualified_brands)}
          sub={k.qualified_brands_goal != null ? `Target ${k.qualified_brands_goal}: ${k.qualified_brands_vs_goal! >= 0 ? `${k.qualified_brands_vs_goal} ahead` : `${-k.qualified_brands_vs_goal!} behind`}` : "No target yet"}
          tone={k.qualified_brands_vs_goal != null ? (k.qualified_brands_vs_goal >= 0 ? "good" : "bad") : undefined} />
        <Stat label="Confirmed sponsors" value={num(k.confirmed_partnerships)}
          sub={k.confirmed_partnerships_goal != null ? `Target ${k.confirmed_partnerships_goal}: ${k.confirmed_partnerships_vs_goal! >= 0 ? `${k.confirmed_partnerships_vs_goal} ahead` : `${-k.confirmed_partnerships_vs_goal!} behind`}` : "No target yet"}
          tone={k.confirmed_partnerships_vs_goal != null ? (k.confirmed_partnerships_vs_goal >= 0 ? "good" : "bad") : undefined} />
        <Stat label="Open deals" value={rupees(k.open_pipeline_value_inr, { compact: true })} sub={`${k.open_opportunities} deals, ${stalled.length} stalled`} />
      </div>

      <section className="panel mb-5 p-5" aria-labelledby="next-h">
        <h2 id="next-h" className="mb-3">Do this next</h2>
        {actions.length === 0 ? (
          <p className="text-muted">Nothing is overdue at this date. Check Deals for anything without a next step.</p>
        ) : (
          <ul className="grid gap-3 lg:grid-cols-2">
            {actions.map((a) => (
              <li key={a.text} className="flex gap-3 rounded-lg border border-line p-3">
                <span className="min-w-10 text-2xl font-bold text-brick">{a.n}</span>
                <div className="flex flex-1 flex-col gap-1">
                  <span className="font-semibold">{a.text}</span>
                  {a.detail && <span className="text-sm text-muted">{a.detail}</span>}
                  <div className="mt-1 flex items-center gap-4">
                    <Link prefetch={false} href={a.href} className="btn py-1">{a.cta}</Link>
                    <AskLink q={a.ask} />
                  </div>
                </div>
              </li>
            ))}
          </ul>
        )}
      </section>

      <div className="mb-5"><CashRiver k={k} cash={cash} /></div>

      <div className="grid gap-5 xl:grid-cols-[1.4fr_1fr]">
        <section className="panel p-5" aria-labelledby="pace-h">
          <h2 id="pace-h" className="mb-1">Pace against target</h2>
          <p className="mb-3 text-sm text-muted">Weekly. Dashed lines are the target in force at the time; it was revised on 15 March.</p>
          <PaceChart data={series} />
        </section>
        <section className="panel p-5" aria-labelledby="ch-h">
          <h2 id="ch-h" className="mb-1">Warm and cold outreach</h2>
          <p className="mb-3 text-sm text-muted">Warm: introductions and the inbound form. Cold: email and LinkedIn.</p>
          <table className="data">
            <thead><tr><th>Outreach</th><th className="num">Deals</th><th className="num">Won</th><th className="num">Cash won</th><th className="num">Open</th></tr></thead>
            <tbody>
              {channels.map((c) => (
                <tr key={c.key}>
                  <td className="font-medium capitalize">{c.key}</td>
                  <td className="num">{c.opportunities}</td>
                  <td className="num">{c.confirmed} <span className="text-muted">({pct(c.opportunities ? c.confirmed / c.opportunities : null)})</span></td>
                  <td className="num">{rupees(c.confirmed_cash_value_inr, { compact: true })}</td>
                  <td className="num">{rupees(c.open_pipeline_value_inr, { compact: true })}</td>
                </tr>
              ))}
            </tbody>
          </table>
          <div className="mt-3"><AskLink q="Compare warm and cold outreach: what does the data show, and what should we change?">Ask the copilot to compare them</AskLink></div>
        </section>
      </div>
    </>
  );
}
