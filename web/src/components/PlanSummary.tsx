"use client";

import type { Effort, Factor, Levers, ScenarioSummary, Uncertainty } from "@/lib/forecast/engine";
import type { Full } from "./PlanView";
import { AskLink } from "./AskLink";

const L = (v: number) => {
  const r = Math.round(v);
  if (r === 0) return "₹0";
  const l = Math.abs(r) / 1e5;
  return `${r < 0 ? "−" : ""}₹${l.toFixed(l >= 10 ? 1 : 2).replace(/\.?0+$/, "")}L`;
};

// Plain names and the evidence behind each bet (the slide 2 wording).
const BET: Record<Factor, { name: string; why: string }> = {
  S1: { name: "Work every qualified brand", why: "2025 left 11 of 36 qualified warm brands without a deal, yet won 24 of 25 warm deals it worked." },
  S2: { name: "Invoice on signing, chase to payment", why: "Worth most if sponsors pay slowly, and it never reduces cash. Its effect is an assumption to test." },
  S3: { name: "Grow warm referrals", why: "Introductions reach a meeting 88% of the time. The largest single source of extra cash." },
  S4: { name: "Inbound sponsor page", why: "Adds cash whatever the payment speed, but the lowest return per hour; extra demand is wasted once packages sell out." },
  S5: { name: "Sell a ₹15k add-on", why: "For sponsors with budget left after their package. Stretch plan only, as a test." },
  S6: { name: "Start four weeks earlier", why: "A calendar decision for the committee that enables every bet." },
};

const CALL = {
  double: { label: "Double down", cls: "bg-teal-soft text-teal" },
  hedge: { label: "Do, as a hedge", cls: "bg-amber-soft text-amber" },
  cap: { label: "Cap", cls: "bg-surface text-ink" },
  test: { label: "Test", cls: "bg-marigold-soft text-marigold-deep" },
} as const;

type Props = {
  data: Full;
  base: Levers; setBase: (l: Levers) => void; stretch: Levers; setStretch: (l: Levers) => void;
  unc: Omit<Uncertainty, "median_delay_days">; setUnc: (u: Omit<Uncertainty, "median_delay_days">) => void;
  eff: Effort; setEff: (e: Effort) => void;
  busy: boolean; err: string | null; problems: string[];
  onSave: () => void; onReset: () => void; onDetails: () => void;
};

function Outcome({ title, desc, s, fast, slow, pick }: { title: string; desc: string; s: ScenarioSummary; fast: ScenarioSummary; slow: ScenarioSummary; pick?: boolean }) {
  const wl = s.workload;
  return (
    <div className={`panel flex flex-col gap-1 p-4 ${pick ? "border-marigold" : ""}`}>
      <div className="font-semibold">{title}</div>
      <div className="text-sm text-muted">{desc}</div>
      <div className="mt-1 text-3xl font-bold" data-testid="scenario-p50">{L(s.cash_before_festival.p50)}</div>
      <div className="text-sm text-muted">likely between {L(s.cash_before_festival.p10)} and {L(s.cash_before_festival.p90)}</div>
      <div className="mt-2 text-sm">If sponsors pay in 10 days: <b>{L(fast.cash_before_festival.p50)}</b>. In 60 days: <b>{L(slow.cash_before_festival.p50)}</b>.</div>
      {wl && wl.share_sims_over_capacity >= 0.2 && (
        <div className="mt-2 rounded-md bg-amber-soft px-2 py-1 text-sm text-amber">Needs extra team hours in its busiest weeks.</div>
      )}
    </div>
  );
}

export function PlanSummary(p: Props) {
  const { data } = p;
  const w = data.worlds.find((x) => x.world === "moderate") ?? data.worlds[1];
  const fast = data.worlds.find((x) => x.world === "fast") ?? data.worlds[0];
  const slow = data.worlds.find((x) => x.world === "slow") ?? data.worlds[2];

  const drivers = [...w.shapley_base].filter((r) => Math.abs(r.mean) >= 500).sort((a, b) => b.mean - a.mean);
  const maxD = Math.max(...drivers.map((d) => d.mean), 1);

  const ranked = data.ranking_base.filter((r) => r.factor !== "S6");
  const robust = ranked.filter((r) => r.classification === "robust" && r.central_cash_per_hour !== null);
  const lowestRobust = robust.length > 1 ? robust.reduce((a, b) => ((a.central_cash_per_hour ?? 0) < (b.central_cash_per_hour ?? 0) ? a : b)).factor : null;
  const callOf = (f: Factor, cls: string, active: boolean): keyof typeof CALL =>
    !active || f === "S5" ? "test" : cls === "conditional" ? "hedge" : f === lowestRobust ? "cap" : "double";
  const add = (rows: typeof w.shapley_base, f: Factor) => rows.find((r) => r.factor === f)?.mean ?? 0;
  const s6 = add(w.shapley_base, "S6");

  return (
    <div className="flex flex-col gap-5">
      <p className="text-sm text-muted">Cash in hand before opening day, for next year&apos;s festival, assuming sponsors pay in about 30 days. Payment speed is the biggest unknown: 2025 kept no payment records.</p>

      <div className="grid gap-3 lg:grid-cols-3">
        <Outcome title="If we repeat 2025" desc="Same 12-week campaign, same habits" s={w.bau} fast={fast.bau} slow={slow.bau} />
        <Outcome title="Base plan" desc="16 weeks, the five bets below" s={w.base} fast={fast.base} slow={slow.base} pick />
        <Outcome title="Stretch plan" desc="The same bets, executed harder" s={w.stretch} fast={fast.stretch} slow={slow.stretch} />
      </div>

      <div className="grid gap-5 xl:grid-cols-[1fr_1.35fr]">
        <section className="panel p-5" aria-labelledby="drv-h">
          <h2 id="drv-h">What adds the extra cash</h2>
          <p className="mb-3 text-sm text-muted">Base plan, average over repeating 2025: {L(w.uplift_base.mean)} in total.</p>
          <ul className="flex flex-col gap-2.5">
            {drivers.map((d) => (
              <li key={d.factor} className="grid grid-cols-[minmax(0,13rem)_1fr_4.5rem] items-center gap-3">
                <span className="text-sm">{BET[d.factor].name}</span>
                <span className="h-3 rounded-sm bg-surface" aria-hidden><span className="block h-3 rounded-sm bg-teal" style={{ width: `${Math.max(2, (d.mean / maxD) * 100)}%` }} /></span>
                <span className="text-right text-sm font-semibold">+{L(d.mean)}</span>
              </li>
            ))}
          </ul>
          <div className="mt-4"><AskLink q="Explain the base plan in plain words: what drives the extra cash, and which assumption matters most?">Ask the copilot to explain it</AskLink></div>
        </section>

        <section className="panel p-5" aria-labelledby="bets-h">
          <h2 id="bets-h">The five bets, ranked</h2>
          <p className="mb-3 text-sm text-muted">Ranked by how well each holds up if sponsors pay slower or faster than expected, per hour of team time.</p>
          <ol className="flex flex-col divide-y divide-line">
            {ranked.map((r, i) => {
              const active = r.reason !== "Switched off in this plan.";
              const c = CALL[callOf(r.factor, r.classification, active)];
              return (
                <li key={r.factor} className="flex gap-3 py-2.5 first:pt-0">
                  <span className="w-5 text-sm font-bold text-muted">{i + 1}</span>
                  <div className="flex-1">
                    <div className="flex flex-wrap items-center gap-2">
                      <span className="font-semibold">{BET[r.factor].name}</span>
                      <span className={`rounded-full px-2 py-0.5 text-xs font-semibold ${c.cls}`}>{c.label}</span>
                    </div>
                    <div className="text-sm text-muted">{BET[r.factor].why}</div>
                  </div>
                  <div className="text-right text-sm">
                    <div className="font-semibold">+{L(add(w.shapley_base, r.factor))}</div>
                    <div className="text-muted">stretch +{L(add(w.shapley_stretch, r.factor))}</div>
                  </div>
                </li>
              );
            })}
          </ol>
          <p className="mt-2 rounded-md bg-marigold-soft/60 px-3 py-2 text-sm">
            <b>Enabler:</b> {BET.S6.name.toLowerCase()} adds {L(s6)}. {BET.S6.why}
          </p>
        </section>
      </div>

      <section className="panel p-5" aria-labelledby="whatif-h">
        <div className="flex flex-wrap items-baseline justify-between gap-2">
          <h2 id="whatif-h">Try your own base plan</h2>
          <button type="button" className="text-sm text-muted underline" onClick={p.onDetails}>Every assumption is in Model details</button>
        </div>
        <p className="mb-4 text-sm text-muted">Change an assumption, then save. The numbers above update, and the copilot uses your saved settings.</p>
        <div className="grid gap-5 md:grid-cols-2 xl:grid-cols-4">
          <label className="flex flex-col gap-1 text-sm">
            <span className="font-medium">More warm referrals: <b>{Math.round(p.base.s3_referral_uplift * 100)}%</b></span>
            <input type="range" min={0} max={100} step={5} value={Math.round(p.base.s3_referral_uplift * 100)}
              onChange={(e) => p.setBase({ ...p.base, s3_referral_uplift: Number(e.target.value) / 100 })} aria-label="More warm referrals, percent" />
            <span className="text-xs text-muted">Default 30%. 2025 had 27 introductions.</span>
          </label>
          <label className="flex flex-col gap-1 text-sm">
            <span className="font-medium">Follow-up speeds payment by: <b>{Math.round(p.base.s2_reminder_effect * 100)}%</b></span>
            <input type="range" min={0} max={25} step={5} value={Math.round(p.base.s2_reminder_effect * 100)}
              onChange={(e) => p.setBase({ ...p.base, s2_reminder_effect: Number(e.target.value) / 100 })} aria-label="Payment speed-up from follow-up, percent" />
            <span className="text-xs text-muted">Default 10%. Untested: set 0% to see the plan without it.</span>
          </label>
          <label className="flex flex-col gap-1 text-sm">
            <span className="font-medium">Hours of work per deal: <b>{p.eff.hours_per_worked_opportunity}</b></span>
            <input type="range" min={2} max={8} step={1} value={p.eff.hours_per_worked_opportunity}
              onChange={(e) => p.setEff({ ...p.eff, hours_per_worked_opportunity: Number(e.target.value) })} aria-label="Hours of work per deal" />
            <span className="text-xs text-muted">Default 4. Drives the team-capacity check.</span>
          </label>
          <label className="flex items-start gap-2 text-sm">
            <input type="checkbox" className="mt-1 h-4 w-4" checked={p.base.s6_extension}
              onChange={(e) => p.setBase({ ...p.base, s6_extension: e.target.checked })} />
            <span><span className="font-medium">Start four weeks earlier</span><span className="block text-xs text-muted">Turn off to see a 12-week campaign.</span></span>
          </label>
        </div>
        <div className="mt-4 flex flex-wrap items-center gap-2">
          <button type="button" className="btn btn-primary" disabled={p.busy} onClick={p.onSave}>{p.busy ? "Running…" : "Save and run"}</button>
          <button type="button" className="btn" disabled={p.busy} onClick={p.onReset}>Restore defaults</button>
          <AskLink q="Why did the forecast change from the defaults? Compare my saved settings with the default plan.">Ask the copilot what changed</AskLink>
        </div>
        {p.err && <p role="alert" className="mt-2 text-brick">{p.err}</p>}
        {p.problems.length > 0 && <ul className="mt-1 list-disc pl-5 text-sm text-brick">{p.problems.map((x) => <li key={x}>{x}</li>)}</ul>}
      </section>
    </div>
  );
}
