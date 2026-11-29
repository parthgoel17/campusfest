// Server-side validation of forecast settings. Used by the Plan API and the copilot, so neither can
// run (or save) a scenario the engine would compute nonsense for, such as a 150% payment speed-up.
import type { Effort, Levers, Uncertainty } from "./engine";

type NumRule = { kind: "num"; min: number; max: number; integer?: boolean; label: string; pct?: boolean };
type BoolRule = { kind: "bool"; label: string };
type EnumRule = { kind: "enum"; values: string[]; label: string };
type Rule = NumRule | BoolRule | EnumRule;

const pct = (label: string, max = 1): NumRule => ({ kind: "num", min: 0, max, label, pct: true });

export const LEVER_RULES: Record<keyof Levers, Rule> = {
  s1_recovery: pct("S1 share of unworked qualified brands recovered"),
  s1_quality: pct("S1 recovered brands' close rate vs worked brands"),
  // Below 100% so a payment can never land before its invoice; 0-25% is the planning range.
  s2_reminder_effect: pct("S2 cut in payment delay", 0.9),
  s2_advance_pilot: { kind: "bool", label: "S2 deposit-before-rights pilot" },
  s2_late_day: { kind: "num", min: -60, max: -1, integer: true, label: "S2 pilot applies to deals signed after day" },
  s2_deposit_share: pct("S2 deposit share"),
  s2_acceptance_loss: pct("S2 late deals that decline deposit terms"),
  s2_gating_effect: pct("S2 faster deposit because rights depend on it", 0.9),
  // Upper bounds keep prospect volume within what the simulation draws (at most 3x 2025).
  s3_referral_uplift: pct("S3 more warm-referral prospects"),
  s4_inbound_uplift: pct("S4 more inbound prospects"),
  s5_premium: { kind: "bool", label: "S5 premium prices" },
  s5_premium_acceptance: pct("S5 buyers accepting the premium"),
  s5_renegotiation_days: { kind: "num", min: 0, max: 30, integer: true, label: "S5 days lost renegotiating a declined premium" },
  s5_addon: { kind: "bool", label: "S5 add-on" },
  s5_addon_price: { kind: "num", min: 0, max: 100000, integer: true, label: "S5 add-on price (Rs)" },
  s5_addon_acceptance: pct("S5 add-on take-up among buyers with room"),
  s5_addon_cap: { kind: "num", min: 0, max: 10, integer: true, label: "S5 add-on deliverables available" },
  s6_extension: { kind: "bool", label: "S6 start four weeks earlier" },
  s6_volume_uplift: pct("S6 extra prospects from earlier start", 0.5),
  s6_extra_productive_days: { kind: "num", min: 0, max: 28, integer: true, label: "S6 extra productive days" },
};

export const UNCERTAINTY_RULES: Record<keyof Omit<Uncertainty, "median_delay_days">, Rule> = {
  sigma: { kind: "num", min: 0, max: 1.5, label: "Spread of payment delays (sigma)" },
  invoice_lag_days: { kind: "num", min: 0, max: 30, label: "Days from confirmation to invoice" },
  rejection_bias: { kind: "enum", values: ["random", "slow_payers", "high_value"], label: "Which late deals decline deposit terms" },
  withdrawal_rate: pct("Chance a confirmed deal later withdraws"),
  signing_deadline_days: { kind: "num", min: 0, max: 30, label: "Signing deadline, days before the festival" },
};

export const EFFORT_RULES: Partial<Record<keyof Effort, Rule>> = {
  hours_per_prospect: { kind: "num", min: 0, max: 40, label: "Hours per prospect screened" },
  hours_per_worked_opportunity: { kind: "num", min: 0, max: 40, label: "Hours per worked opportunity" },
  hours_per_cash_deal_collection: { kind: "num", min: 0, max: 40, label: "Hours per invoice chased" },
};

export class ValidationError extends Error {
  constructor(public problems: string[]) { super(`Invalid forecast settings: ${problems.join("; ")}`); }
}

function check(where: string, obj: unknown, rules: Record<string, Rule | undefined>, problems: string[]) {
  if (obj === undefined || obj === null) return;
  if (typeof obj !== "object" || Array.isArray(obj)) { problems.push(`${where} must be an object`); return; }
  for (const [k, v] of Object.entries(obj as Record<string, unknown>)) {
    const r = rules[k];
    if (!r) { problems.push(`${where}.${k} is not a setting`); continue; }
    if (r.kind === "bool") { if (typeof v !== "boolean") problems.push(`${r.label} must be true or false`); continue; }
    if (r.kind === "enum") { if (typeof v !== "string" || !r.values.includes(v)) problems.push(`${r.label} must be one of ${r.values.join(", ")}`); continue; }
    if (typeof v !== "number" || !Number.isFinite(v)) { problems.push(`${r.label} must be a number`); continue; }
    if (v < r.min || v > r.max) {
      const fmt = (x: number) => (r.pct ? `${Math.round(x * 100)}%` : String(x));
      problems.push(`${r.label} must be between ${fmt(r.min)} and ${fmt(r.max)} (got ${fmt(v)})`);
    } else if (r.integer && !Number.isInteger(v)) problems.push(`${r.label} must be a whole number`);
  }
}

export type ForecastSettings = {
  base?: Partial<Levers>; stretch?: Partial<Levers>;
  uncertainty?: Partial<Omit<Uncertainty, "median_delay_days">>;
  effort?: Partial<Pick<Effort, "hours_per_prospect" | "hours_per_worked_opportunity" | "hours_per_cash_deal_collection">>;
  include_app_edits?: boolean;
};

/** Throws ValidationError listing every problem; returns the settings unchanged when valid. */
export function validateSettings(input: unknown): ForecastSettings {
  const problems: string[] = [];
  if (input === undefined || input === null) return {};
  if (typeof input !== "object" || Array.isArray(input)) throw new ValidationError(["settings must be an object"]);
  const s = input as Record<string, unknown>;
  for (const k of Object.keys(s)) if (!["base", "stretch", "uncertainty", "effort", "include_app_edits", "sims"].includes(k)) problems.push(`${k} is not a setting`);
  check("base", s.base, LEVER_RULES, problems);
  check("stretch", s.stretch, LEVER_RULES, problems);
  check("uncertainty", s.uncertainty, UNCERTAINTY_RULES, problems);
  check("effort", s.effort, EFFORT_RULES, problems);
  if (s.include_app_edits !== undefined && typeof s.include_app_edits !== "boolean") problems.push("include_app_edits must be true or false");
  if (problems.length) throw new ValidationError(problems);
  return { base: s.base as never, stretch: s.stretch as never, uncertainty: s.uncertainty as never, effort: s.effort as never,
    include_app_edits: s.include_app_edits as boolean | undefined };
}
