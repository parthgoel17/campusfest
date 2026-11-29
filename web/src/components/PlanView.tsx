"use client";

import Link from "next/link";
import { useState } from "react";
import type { Effort, ForecastOutput, Levers, Uncertainty, RankingRow, ScenarioSummary, ShapleyRow } from "@/lib/forecast/engine";
import { FACTOR_NAMES } from "@/lib/forecast/engine";
import { rupees } from "@/lib/format";
import { WorkloadChart } from "./WorkloadChart";
import { PlanSummary } from "./PlanSummary";

import { LEVER_RULES } from "@/lib/forecast/validate";

export type Full = ForecastOutput & {
  params: { base: Levers; stretch: Levers; uncertainty: Omit<Uncertainty, "median_delay_days">; effort: Effort; include_app_edits: boolean };
  settings: { source: "saved" | "defaults"; saved_at: string | null; saved_by: string | null };
};
type PlanKey = "bau" | "base" | "stretch";

// Always in lakhs so every figure on the page reads on one scale.
const L = (v: number) => {
  const r = Math.round(v);
  if (r === 0) return "₹0";
  const l = Math.abs(r) / 1e5;
  return `${r < 0 ? "−" : ""}₹${l.toFixed(l >= 10 ? 1 : 2).replace(/\.?0+$/, "")}L`;
};
const pctTxt = (v: number) => `${Math.round(v * 100)}%`;
const hrs = (v: number) => `${Math.round(v)}h`;
const PLAN_LABEL: Record<PlanKey, string> = { bau: "Business as usual", base: "Base plan", stretch: "Stretch plan" };

const CLASS = {
  robust: { label: "Robust to payment speed", cls: "bg-teal-soft text-teal" },
  conditional: { label: "Conditional", cls: "bg-amber-soft text-amber" },
  experimental: { label: "Experimental", cls: "bg-marigold-soft text-marigold-deep" },
  deprioritised: { label: "Deprioritised", cls: "bg-surface text-muted" },
} as const;

function ScenarioCard({ title, desc, s, worlds, pick }: { title: string; desc: string; s: ScenarioSummary; worlds: ScenarioSummary[]; pick?: boolean }) {
  const lo = Math.min(...worlds.map((w) => w.cash_before_festival.p50));
  const hi = Math.max(...worlds.map((w) => w.cash_before_festival.p50));
  const wl = s.workload;
  return (
    <div className={`panel p-4 ${pick ? "border-marigold" : ""}`}>
      <div className="font-semibold">{title}</div>
      <div className="mb-2 text-sm text-muted">{desc}</div>
      <div className="nums text-3xl font-bold" data-testid="scenario-p50">{L(s.cash_before_festival.p50)}</div>
      <div className="text-sm text-muted">cash before the festival, median</div>
      <dl className="mt-3 grid grid-cols-2 gap-x-3 gap-y-1 text-sm">
        <dt className="text-muted">P10 to P90</dt><dd className="nums">{L(s.cash_before_festival.p10)} to {L(s.cash_before_festival.p90)}</dd>
        <dt className="text-muted">Across payment worlds</dt><dd className="nums">{L(lo)} to {L(hi)}</dd>
        <dt className="text-muted">Confirmed cash value</dt><dd className="nums">{L(s.confirmed_cash_value.mean)}</dd>
        <dt className="text-muted">Cash deals</dt><dd className="nums">{s.cash_deals.mean.toFixed(1)}{s.mean_addons > 0.05 ? `, ${s.mean_addons.toFixed(1)} with add-on` : ""}</dd>
        <dt className="text-muted">Budgets of sponsors turned away</dt><dd className="nums">{s.mean_rejected_demand > 0.05 ? `${L(s.mean_rejected_demand_value)} (${s.mean_rejected_demand.toFixed(1)} sponsors)` : "None"}</dd>
        {wl && <><dt className="text-muted">Team-hours, busiest week</dt><dd className="nums">{hrs(wl.peak_week_mean)} of {hrs(wl.capacity_per_week)}</dd></>}
      </dl>
      {wl && wl.share_sims_over_capacity >= 0.2 && (
        <p className="mt-3 rounded-md bg-amber-soft px-3 py-2 text-sm text-amber">
          Needs extra hours: some week exceeds team capacity in {pctTxt(wl.share_sims_over_capacity)} of runs ({wl.weeks_over_capacity_mean.toFixed(1)} weeks on average). These figures assume that work gets staffed.
        </p>
      )}
    </div>
  );
}

function ShapleyTable({ rows, uplift }: { rows: ShapleyRow[]; uplift: number }) {
  return (
    <table className="data">
      <thead><tr><th>Strategy</th><th className="num">Average</th><th className="num">P10 to P90</th><th className="num">Share</th><th className="num">Extra worked deals</th></tr></thead>
      <tbody>
        {rows.map((r) => (
          <tr key={r.factor}>
            <td><span className="font-medium">{r.factor}</span> {FACTOR_NAMES[r.factor]}</td>
            <td className={`num font-semibold ${r.mean < 0 ? "text-brick" : ""}`}>{L(r.mean)}</td>
            <td className="num whitespace-nowrap text-muted">{L(r.p10)} to {L(r.p90)}</td>
            <td className="num">{uplift ? pctTxt(r.share_of_uplift) : "—"}</td>
            <td className="num">{r.extra_worked.toFixed(1)}</td>
          </tr>
        ))}
        <tr><td className="font-semibold">Mean uplift over business as usual</td><td className="num font-bold">{L(uplift)}</td><td></td><td className="num">100%</td><td></td></tr>
      </tbody>
    </table>
  );
}

function RankingTable({ rows, worlds }: { rows: RankingRow[]; worlds: { world: string; label: string }[] }) {
  return (
    <table className="data">
      <thead>
        <tr><th>Strategy</th><th>Class</th>{worlds.map((w) => <th key={w.world} className="num">{w.label}</th>)}<th className="num">Team-hours</th><th className="num">₹ per hour, moderate</th><th className="num">₹ per hour, weakest world</th><th className="num">Worst regret ₹/hr</th></tr>
      </thead>
      <tbody>
        {rows.map((r) => (
          <tr key={r.factor}>
            <td className="max-w-72"><span className="font-medium">{r.factor}</span> {r.name}<div className="text-xs text-muted">{r.reason}</div></td>
            <td><span className={`rounded-full px-2 py-0.5 text-xs font-semibold ${CLASS[r.classification].cls}`}>{CLASS[r.classification].label}</span></td>
            {worlds.map((w) => <td key={w.world} className={`num ${r.contribution_by_world[w.world] < 0 ? "text-brick" : ""}`}>{L(r.contribution_by_world[w.world])}</td>)}
            <td className="num whitespace-nowrap">{Math.round(r.hours)}<div className="text-xs text-muted">{Math.round(r.programme_hours)} programme + {Math.round(r.variable_hours)} deal work</div></td>
            <td className="num">{r.central_cash_per_hour === null ? "—" : rupees(Math.round(r.central_cash_per_hour))}</td>
            <td className="num">{r.worst_world_cash_per_hour === null ? "—" : rupees(Math.round(r.worst_world_cash_per_hour))}</td>
            <td className="num text-muted">{r.max_regret_per_hour === null ? "—" : rupees(Math.round(r.max_regret_per_hour))}</td>
          </tr>
        ))}
      </tbody>
    </table>
  );
}

const LEVER_FIELDS: { key: keyof Levers; label: string; kind: "pct" | "bool" | "inr" | "num" }[] = [
  { key: "s1_recovery", label: "S1 share of unworked qualified brands recovered", kind: "pct" },
  { key: "s1_quality", label: "S1 recovered brands' close rate vs worked brands", kind: "pct" },
  { key: "s2_reminder_effect", label: "S2 cut in payment delay from structured follow-up", kind: "pct" },
  { key: "s2_advance_pilot", label: "S2 optional: cleared deposit before rights, late deals", kind: "bool" },
  { key: "s2_acceptance_loss", label: "S2 late deals that decline deposit terms", kind: "pct" },
  { key: "s2_gating_effect", label: "S2 faster deposit because rights depend on it", kind: "pct" },
  { key: "s3_referral_uplift", label: "S3 more warm-referral prospects", kind: "pct" },
  { key: "s4_inbound_uplift", label: "S4 more inbound prospects", kind: "pct" },
  { key: "s5_premium", label: "S5 premium prices on title and associate", kind: "bool" },
  { key: "s5_premium_acceptance", label: "S5 buyers accepting the premium", kind: "pct" },
  { key: "s5_addon", label: "S5 add-on offered on every package", kind: "bool" },
  { key: "s5_addon_price", label: "S5 add-on price", kind: "inr" },
  { key: "s5_addon_acceptance", label: "S5 buyers with budget room who take the add-on", kind: "pct" },
  { key: "s5_addon_cap", label: "S5 add-on deliverables available", kind: "num" },
  { key: "s6_extension", label: "S6 start four weeks earlier", kind: "bool" },
  { key: "s6_volume_uplift", label: "S6 extra prospects from earlier start", kind: "pct" },
];

function LeverInput({ v, kind, onChange, label, field }: { v: number | boolean; kind: "pct" | "bool" | "inr" | "num"; onChange: (v: number | boolean) => void; label: string; field: keyof Levers }) {
  if (kind === "bool") return <input type="checkbox" aria-label={label} checked={Boolean(v)} onChange={(e) => onChange(e.target.checked)} className="h-4 w-4" />;
  const r = LEVER_RULES[field];
  const lim = r.kind === "num" ? (kind === "pct" ? { min: r.min * 100, max: r.max * 100 } : { min: r.min, max: r.max }) : {};
  return <input type="number" aria-label={label} {...lim} className="input w-24 py-0.5 text-right" step={kind === "pct" ? 5 : kind === "inr" ? 1000 : 1}
    value={kind === "pct" ? Math.round(Number(v) * 100) : Number(v)}
    onChange={(e) => onChange(kind === "pct" ? Number(e.target.value) / 100 : Number(e.target.value))} />;
}

export function PlanView({ initial }: { initial: Full }) {
  const [data, setData] = useState<Full>(initial);
  const [base, setBase] = useState<Levers>(initial.params.base);
  const [stretch, setStretch] = useState<Levers>(initial.params.stretch);
  const [unc, setUnc] = useState(initial.params.uncertainty);
  const [eff, setEff] = useState(initial.params.effort);
  const [includeApp, setIncludeApp] = useState(initial.params.include_app_edits);
  const [problems, setProblems] = useState<string[]>([]);
  const [worldId, setWorldId] = useState("moderate");
  const [which, setWhich] = useState<"base" | "stretch">("base");
  const [loadPlan, setLoadPlan] = useState<PlanKey>("base");
  const [view, setView] = useState<"summary" | "details">("summary");
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState<string | null>(null);

  const w = data.worlds.find((x) => x.world === worldId) ?? data.worlds[0];
  const cc = data.calibration_check;
  const sens = data.sensitivities;
  const wl = w[loadPlan].workload!;
  const run = async (body: object) => {
    setBusy(true); setErr(null); setProblems([]);
    try {
      const r = await fetch("/api/forecast", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) });
      const j = await r.json();
      if (!r.ok) { if (j.problems) setProblems(j.problems); throw new Error(j.problems ? "Some settings are out of range; nothing was saved." : j.error); }
      setData(j); setBase(j.params.base); setStretch(j.params.stretch); setUnc(j.params.uncertainty); setEff(j.params.effort); setIncludeApp(j.params.include_app_edits);
    } catch (e) { setErr(e instanceof Error ? e.message : String(e)); } finally { setBusy(false); }
  };
  const saveAndRun = () => run({ settings: { base, stretch, uncertainty: unc, include_app_edits: includeApp,
    effort: { hours_per_worked_opportunity: eff.hours_per_worked_opportunity, hours_per_prospect: eff.hours_per_prospect, hours_per_cash_deal_collection: eff.hours_per_cash_deal_collection } } });
  const tab = (active: boolean) => `rounded-full border px-3 py-1 text-sm ${active ? "border-ink bg-ink text-white" : "border-line bg-white"}`;
  const medianDiff = (k: "base" | "stretch") => w[k].cash_before_festival.p50 - w.bau.cash_before_festival.p50;

  const details = (
    <div className="flex flex-col gap-5">
      <p className="text-sm text-muted" data-testid="settings-source">
        {data.settings.source === "saved"
          ? <>Showing the saved plan settings (saved {new Date(data.settings.saved_at!).toLocaleString("en-IN", { dateStyle: "medium", timeStyle: "short" })}). The copilot uses the same settings.</>
          : <>Showing the default settings. Change any assumption below and choose Save and run; the copilot will use the same settings.</>}
        {" "}Calibrated on the {data.params.include_app_edits ? "data including app edits" : "original 2025 dataset"}. Figures assume the simulated workload gets staffed.
      </p>
      <div className="flex flex-wrap items-center gap-2" role="group" aria-label="Payment world">
        <span className="text-sm text-muted">Payment world:</span>
        {data.worlds.map((x) => (
          <button key={x.world} type="button" className={tab(x.world === worldId)} onClick={() => setWorldId(x.world)} aria-pressed={x.world === worldId}>
            {x.label}, {x.median_delay_days}-day median
          </button>
        ))}
        <span className="text-sm text-muted">No world is assumed more likely than another.</span>
      </div>

      <div className="grid gap-3 lg:grid-cols-3">
        <ScenarioCard title="Business as usual" desc="12 weeks, 2025 rates, full invoice due at confirmation" s={w.bau} worlds={data.worlds.map((x) => x.bau)} />
        <ScenarioCard title="Base plan" desc="16 weeks, base strategy settings" s={w.base} worlds={data.worlds.map((x) => x.base)} pick />
        <ScenarioCard title="Stretch plan" desc="16 weeks, stronger execution" s={w.stretch} worlds={data.worlds.map((x) => x.stretch)} />
      </div>

      <section className="panel p-5" aria-labelledby="shap-h">
        <h2 id="shap-h">Where the extra cash comes from</h2>
        <p className="mb-3 text-sm text-muted">
          Exact Shapley attribution over all 64 combinations of the six levers, computed per simulation on paired draws, in the {w.label.toLowerCase()} world.
          It splits the <em>mean</em> uplift ({L(w.uplift_base.mean)} base, {L(w.uplift_stretch.mean)} stretch); the difference between medians is {L(medianDiff("base"))} and {L(medianDiff("stretch"))}.
          This allocates the modelled uplift and does not prove it will happen.
        </p>
        <div className="grid gap-5 xl:grid-cols-2">
          <div className="overflow-x-auto"><h3 className="mb-1">Base plan</h3><ShapleyTable rows={w.shapley_base} uplift={w.uplift_base.mean} /></div>
          <div className="overflow-x-auto"><h3 className="mb-1">Stretch plan</h3><ShapleyTable rows={w.shapley_stretch} uplift={w.uplift_stretch.mean} /></div>
        </div>
      </section>

      <section className="panel overflow-x-auto p-5" aria-labelledby="rank-h">
        <div className="mb-2 flex flex-wrap items-center justify-between gap-2">
          <h2 id="rank-h">Which bets hold up whatever the payment world</h2>
          <div className="flex gap-1">
            <button type="button" className={tab(which === "base")} onClick={() => setWhich("base")}>Base</button>
            <button type="button" className={tab(which === "stretch")} onClick={() => setWhich("stretch")}>Stretch</button>
          </div>
        </div>
        <p className="mb-3 text-sm text-muted">
          Team-hours are each strategy&apos;s own programme plus its Shapley share of the extra deal work (prospects screened, opportunities worked, invoices chased),
          so shared work is never counted twice. Ordered by minimax regret: the lowest worst-case shortfall in ₹ per team-hour against the best strategy in the same payment world comes first.
          &quot;Robust&quot; covers payment speed only, not the chance that a strategy&apos;s own assumed effect is wrong; the 5% share cut-off is a judgement call.
        </p>
        {(() => {
          const rows = which === "base" ? data.ranking_base : data.ranking_stretch;
          const note = rows.find((r) => r.saturation_note)?.saturation_note;
          return <>
            {note && <p className="mb-3 rounded-md bg-amber-soft px-3 py-2 text-sm text-amber">{note} Affected: {rows.filter((r) => r.saturation_note).map((r) => r.factor).join(", ")}.</p>}
            <RankingTable rows={rows} worlds={data.worlds} />
          </>;
        })()}
      </section>

      <section className="panel p-5" aria-labelledby="load-h">
        <div className="mb-2 flex flex-wrap items-center justify-between gap-2">
          <h2 id="load-h">Can the team carry it?</h2>
          <div className="flex gap-1" role="group" aria-label="Plan shown">
            {(["bau", "base", "stretch"] as PlanKey[]).map((k) => (
              <button key={k} type="button" className={tab(loadPlan === k)} onClick={() => setLoadPlan(k)} aria-pressed={loadPlan === k}>{PLAN_LABEL[k]}</button>
            ))}
          </div>
        </div>
        <p className="mb-3 text-sm text-muted">
          Simulated team-hours each week, against the capacity on the <Link prefetch={false} href="/resources" className="underline">Budget &amp; team</Link> page.
          Deal work uses {eff.hours_per_worked_opportunity}h per worked opportunity, {eff.hours_per_prospect}h per prospect screened and {eff.hours_per_cash_deal_collection}h per invoice chased. These are estimates to validate with the team.
        </p>
        <div className="grid gap-5 xl:grid-cols-[minmax(0,1fr)_17rem]">
          <div className="min-w-0"><WorkloadChart w={wl} /></div>
          <dl className="grid grid-cols-[1fr_auto] content-start gap-x-3 gap-y-1.5 text-sm">
            <dt className="text-muted">Total team-hours</dt><dd className="nums text-right">{hrs(wl.total_hours.mean)}</dd>
            <dt className="text-muted">Busiest week, average</dt><dd className="nums text-right">{hrs(wl.peak_week_mean)}</dd>
            <dt className="text-muted">Busiest week, busy case (P90)</dt><dd className="nums text-right">{hrs(wl.peak_week_p90)}</dd>
            <dt className="text-muted">Weeks over capacity</dt><dd className="nums text-right">{wl.weeks_over_capacity_mean.toFixed(1)}</dd>
            <dt className="text-muted">Runs with any week over</dt><dd className="nums text-right">{pctTxt(wl.share_sims_over_capacity)}</dd>
            <dt className="text-muted">Collection work, busiest week</dt><dd className="nums text-right">{hrs(wl.peak_collections_week_mean)}</dd>
          </dl>
        </div>
        {sens && (
          <div className="mt-4 overflow-x-auto">
            <h3 className="mb-1">If deal work takes more or less time</h3>
            <table className="data">
              <thead><tr><th>Hours per worked deal</th><th className="num">Total, as usual</th><th className="num">Total, base</th><th className="num">Total, stretch</th><th className="num">Busiest week, base (P90)</th><th className="num">Busiest week, stretch (P90)</th><th className="num">Weeks over, stretch</th></tr></thead>
              <tbody>{sens.effort_per_opportunity.map((r) => (
                <tr key={r.hours}><td>{r.hours}h</td><td className="num">{hrs(r.bau_total)}</td><td className="num">{hrs(r.base_total)}</td><td className="num">{hrs(r.stretch_total)}</td>
                  <td className="num">{hrs(r.base_peak_p90)}</td><td className="num">{hrs(r.stretch_peak_p90)}</td><td className="num">{r.stretch_weeks_over_capacity.toFixed(1)}</td></tr>
              ))}</tbody>
            </table>
            <p className="mt-2 text-xs text-muted">
              Reconciliation, moderate world: strategies are credited with {data.effort_reconciliation.map((r) => `${hrs(r.attributed_variable_hours)} of deal work in the ${r.plan} plan, against ${hrs(r.plan_minus_bau_variable_hours)} actually added`).join("; ")}.
            </p>
          </div>
        )}
      </section>

      {sens && (
        <section className="panel p-5" aria-labelledby="stress-h">
          <h2 id="stress-h">Stress tests</h2>
          <p className="mb-3 text-sm text-muted">Median cash before the festival when one assumption changes and everything else stays at the plan settings.</p>
          <div className="grid gap-5 xl:grid-cols-2">
            <div className="overflow-x-auto xl:col-span-2">
              <h3 className="mb-1">If structured follow-up does not speed up payment</h3>
              <table className="data">
                <thead><tr><th>Cut in payment delay</th>{data.worlds.map((x) => <th key={`b${x.world}`} className="num">Base, {x.label.split(" ")[0].toLowerCase()}</th>)}{data.worlds.map((x) => <th key={`s${x.world}`} className="num">Stretch, {x.label.split(" ")[0].toLowerCase()}</th>)}</tr></thead>
                <tbody>{sens.reminder_effect.map((r) => (
                  <tr key={r.effect}><td>{pctTxt(r.effect)}</td>
                    {data.worlds.map((x) => <td key={`b${x.world}`} className="num">{L(r.base_p50[x.world])}</td>)}
                    {data.worlds.map((x) => <td key={`s${x.world}`} className="num">{L(r.stretch_p50[x.world])}</td>)}</tr>
                ))}</tbody>
              </table>
            </div>
            <div className="overflow-x-auto xl:col-span-2">
              <h3 className="mb-1">If deals may sign closer to the festival</h3>
              <table className="data">
                <thead><tr><th>Signing deadline</th>{data.worlds.map((x) => <th key={`b${x.world}`} className="num">Base, {x.label.split(" ")[0].toLowerCase()}</th>)}{data.worlds.map((x) => <th key={`s${x.world}`} className="num">Stretch, {x.label.split(" ")[0].toLowerCase()}</th>)}</tr></thead>
                <tbody>{sens.signing_deadline.map((r) => (
                  <tr key={r.days_before}><td>{r.days_before} days before</td>
                    {data.worlds.map((x) => <td key={`b${x.world}`} className="num">{L(r.base_p50[x.world])}</td>)}
                    {data.worlds.map((x) => <td key={`s${x.world}`} className="num">{L(r.stretch_p50[x.world])}</td>)}</tr>
                ))}</tbody>
              </table>
            </div>
            <div className="overflow-x-auto">
              <h3 className="mb-1">More acquisition once packages run out (stretch)</h3>
              <table className="data">
                <thead><tr><th></th>{data.worlds.map((x) => <th key={x.world} className="num">{x.label}</th>)}<th className="num">Turned away</th></tr></thead>
                <tbody>{sens.acquisition_at_saturation.map((r) => (
                  <tr key={r.label}><td>{r.label}</td>{data.worlds.map((x) => <td key={x.world} className="num">{L(r.p50[x.world])}</td>)}<td className="num">{r.turned_away.toFixed(1)}</td></tr>
                ))}</tbody>
              </table>
            </div>
            <div className="overflow-x-auto">
              <h3 className="mb-1">Add-on take-up (stretch, moderate payers)</h3>
              <table className="data">
                <thead><tr><th>Take-up among buyers with room</th><th className="num">Cash before</th><th className="num">Confirmed</th><th className="num">Add-ons</th></tr></thead>
                <tbody>{sens.addon_acceptance.map((r) => (
                  <tr key={r.acceptance}><td>{pctTxt(r.acceptance)}</td><td className="num">{L(r.stretch_p50)}</td><td className="num">{L(r.stretch_confirmed_mean)}</td><td className="num">{r.addons_mean.toFixed(1)}</td></tr>
                ))}</tbody>
              </table>
            </div>
          </div>
        </section>
      )}

      <div className="grid gap-5 xl:grid-cols-2">
        <section className="panel overflow-x-auto p-5" aria-labelledby="inv-h">
          <h2 id="inv-h">Package inventory</h2>
          <p className="mb-3 text-sm text-muted">Average packages sold out of capacity: {data.ceilings.packages} packages, {L(data.ceilings.list_price_inr)} at list price{data.ceilings.addon_capacity_inr > 0 ? `, ${L(data.ceilings.experimental_inr)} with every add-on sold` : ""}. In-kind deals take no package except up to 2 unsold stalls. Sponsors buy the most expensive package their budget covers that is still available, first come first served.</p>
          <table className="data">
            <thead><tr><th>Package</th><th className="num">Capacity</th><th className="num">Business as usual</th><th className="num">Base</th><th className="num">Stretch</th></tr></thead>
            <tbody>
              {w.base.tier_utilisation.map((t, i) => (
                <tr key={t.id}>
                  <td>{t.label}</td><td className="num">{t.capacity}</td>
                  {[w.bau, w.base, w.stretch].map((s, j) => {
                    const sold = s.tier_utilisation[i].mean_sold;
                    return <td key={j} className={`num ${sold >= t.capacity - 0.05 ? "font-semibold text-brick" : ""}`}>{sold.toFixed(1)}</td>;
                  })}
                </tr>
              ))}
              <tr><td className="text-muted">Moved to a cheaper package</td><td></td>{[w.bau, w.base, w.stretch].map((s, j) => <td key={j} className="num text-muted">{s.mean_downgraded.toFixed(1)}</td>)}</tr>
            </tbody>
          </table>
        </section>

        <section className="panel p-5" aria-labelledby="cal-h">
          <h2 id="cal-h">Does the model reproduce 2025?</h2>
          <p className="mb-1 text-sm text-muted">Calibrated on the {data.params.include_app_edits ? "data including app edits, so this benchmark moves when the data is edited" : "original 2025 dataset; app edits cannot move this benchmark"}.</p>
          <p className="mb-3 text-sm text-muted">Business as usual simulated with 2025&apos;s actual deal values, before any strategy. Nothing is forced to match. This shows calibration, not predictive accuracy.</p>
          <table className="data">
            <thead><tr><th></th><th className="num">Simulated</th><th className="num">2025 actual</th></tr></thead>
            <tbody>
              <tr><td>Cash deals</td><td className="num">{cc.simulated_cash_deals.mean.toFixed(1)}</td><td className="num">{cc.historical_cash_deals}</td></tr>
              <tr><td>Confirmed cash value</td><td className="num">{L(cc.simulated_cash_value.mean)}</td><td className="num">{L(cc.historical_cash_value_inr)}</td></tr>
              <tr><td>Median confirmation, days before festival</td><td className="num">{Math.round(-cc.simulated_confirmation_day_median)}</td><td className="num">{Math.round(-cc.historical_confirmation_day_median)}</td></tr>
              <tr><td>Same deals priced on our package ladder</td><td className="num">{L(cc.package_basis_bau_value.mean)}</td><td className="num text-muted">—</td></tr>
            </tbody>
          </table>
          <h3 className="mb-1 mt-4">Deterministic historical sensitivity</h3>
          <p className="mb-2 text-sm text-muted">2025&apos;s 20 cash deals, invoiced in full at confirmation and paid exactly this many days later, with no defaults.</p>
          <table className="data">
            <thead><tr><th>Every sponsor pays after</th><th className="num">Cash before the festival</th></tr></thead>
            <tbody>{data.deterministic_sensitivity.map((d) => <tr key={d.delay_days}><td>{d.delay_days === 0 ? "Same day" : `${d.delay_days} days`}</td><td className="num">{L(d.cash_before_festival_inr)}</td></tr>)}</tbody>
          </table>
        </section>
      </div>

      <section className="panel p-5" aria-labelledby="ass-h">
        <h2 id="ass-h">Assumptions</h2>
        <p className="mb-3 text-sm text-muted">Strategy settings and workload figures are assumptions to test, not facts in the data. Change any value and rerun; results use {data.sims} paired simulations.</p>
        <div className="grid gap-5 xl:grid-cols-[1.4fr_1fr]">
          <table className="data">
            <thead><tr><th>Lever</th><th className="num">Base</th><th className="num">Stretch</th></tr></thead>
            <tbody>
              {LEVER_FIELDS.map((f) => (
                <tr key={f.key}>
                  <td className="text-sm">{f.label}{f.kind === "pct" ? " (%)" : f.kind === "inr" ? " (₹)" : ""}</td>
                  <td className="num"><LeverInput field={f.key} label={`${f.label}, base`} v={base[f.key] as number | boolean} kind={f.kind} onChange={(v) => setBase({ ...base, [f.key]: v })} /></td>
                  <td className="num"><LeverInput field={f.key} label={`${f.label}, stretch`} v={stretch[f.key] as number | boolean} kind={f.kind} onChange={(v) => setStretch({ ...stretch, [f.key]: v })} /></td>
                </tr>
              ))}
            </tbody>
          </table>
          <div className="flex flex-col gap-3 text-sm">
            <label className="field"><span>Spread of payment delays (lognormal sigma)</span>
              <input type="number" step={0.1} min={0} max={1.5} className="input" value={unc.sigma} onChange={(e) => setUnc({ ...unc, sigma: Number(e.target.value) })} /></label>
            <label className="field"><span>Days from confirmation to invoice</span>
              <input type="number" min={0} max={30} className="input" value={unc.invoice_lag_days} onChange={(e) => setUnc({ ...unc, invoice_lag_days: Number(e.target.value) })} /></label>
            <label className="field"><span>Which late deals decline deposit terms (optional pilot)</span>
              <select className="input" value={unc.rejection_bias} onChange={(e) => setUnc({ ...unc, rejection_bias: e.target.value as Uncertainty["rejection_bias"] })}>
                <option value="random">A random mix</option><option value="slow_payers">The slowest payers</option><option value="high_value">The biggest sponsors</option>
              </select></label>
            <label className="field"><span>Chance a confirmed deal later withdraws (%)</span>
              <input type="number" min={0} max={100} className="input" value={Math.round(unc.withdrawal_rate * 100)} onChange={(e) => setUnc({ ...unc, withdrawal_rate: Number(e.target.value) / 100 })} /></label>
            <label className="field"><span>Signing deadline, days before the festival (delivery lead time)</span>
              <input type="number" min={0} max={30} className="input" value={unc.signing_deadline_days} onChange={(e) => setUnc({ ...unc, signing_deadline_days: Number(e.target.value) })} /></label>
            <label className="flex items-center gap-2"><input type="checkbox" className="h-4 w-4" checked={includeApp} onChange={(e) => setIncludeApp(e.target.checked)} />
              <span>Recalibrate on data including app edits (default: original 2025 dataset only)</span></label>
            <label className="field"><span>Hours per worked opportunity</span>
              <input type="number" min={0} max={40} step={0.5} className="input" value={eff.hours_per_worked_opportunity} onChange={(e) => setEff({ ...eff, hours_per_worked_opportunity: Number(e.target.value) })} /></label>
            <label className="field"><span>Hours per prospect screened</span>
              <input type="number" min={0} max={40} step={0.25} className="input" value={eff.hours_per_prospect} onChange={(e) => setEff({ ...eff, hours_per_prospect: Number(e.target.value) })} /></label>
            <label className="field"><span>Hours per invoice chased</span>
              <input type="number" min={0} max={40} step={0.5} className="input" value={eff.hours_per_cash_deal_collection} onChange={(e) => setEff({ ...eff, hours_per_cash_deal_collection: Number(e.target.value) })} /></label>
            <p className="text-xs text-muted">
              Programme hours when a strategy is on: {Object.entries(eff.programme).map(([k, v]) => `${k} ${v.setup ? `${v.setup}h setup` : ""}${v.setup && v.weekly ? " + " : ""}${v.weekly ? `${v.weekly}h/week` : ""}`).join(", ")}. Team capacity ({hrs(eff.team_capacity_per_week)}/week) comes from Budget &amp; team.
            </p>
            <div className="mt-1 flex flex-wrap gap-2">
              <button type="button" className="btn btn-primary" disabled={busy}
                onClick={saveAndRun}>
                {busy ? "Running…" : "Save and run"}</button>
              <button type="button" className="btn" disabled={busy} onClick={() => run({ reset: true })}>Restore defaults</button>
            </div>
            {err && <p role="alert" className="text-brick">{err}</p>}
            {problems.length > 0 && <ul className="list-disc pl-5 text-sm text-brick">{problems.map((p) => <li key={p}>{p}</li>)}</ul>}
            <ul className="mt-2 list-disc pl-5 text-xs text-muted">
              {Object.entries(data.assumptions).map(([k, v]) => <li key={k}><span className="font-medium">{k.replaceAll("_", " ")}:</span> {String(v)}</li>)}
            </ul>
          </div>
        </div>
      </section>
    </div>
  );

  return (
    <div className="flex flex-col gap-4">
      <div className="flex flex-wrap items-center gap-2 border-b border-line" role="tablist" aria-label="Plan views">
        {([["summary", "Summary"], ["details", "Model details"]] as const).map(([id, label]) => (
          <button key={id} type="button" role="tab" aria-selected={view === id} onClick={() => setView(id)}
            className={`-mb-px border-b-2 px-3 py-2 text-sm font-semibold ${view === id ? "border-ink text-ink" : "border-transparent text-muted hover:text-ink"}`}>
            {label}
          </button>
        ))}
        <span className="ml-auto pb-1 text-sm text-muted">{data.settings.source === "saved" ? "Using your saved settings" : "Using the default settings"}</span>
      </div>
      {view === "summary" ? (
        <PlanSummary data={data} base={base} setBase={setBase} stretch={stretch} setStretch={setStretch} unc={unc} setUnc={setUnc}
          eff={eff} setEff={setEff} busy={busy} err={err} problems={problems} onSave={saveAndRun} onReset={() => run({ reset: true })} onDetails={() => setView("details")} />
      ) : details}
    </div>
  );
}
