/**
 * CampusFest sponsorship forecast engine (pure TypeScript, no I/O).
 *
 * Deal-level Monte Carlo of the WARM sponsorship funnel, from first touch to cash received before the
 * festival opens. Calibrated live from the data (forecast_calibration()). Cold outreach produced no
 * surviving deal in 2025 and is not modelled as a revenue source.
 *
 * Timeline (days relative to the festival; negative = before):
 *   arrival -> qualified (+d1) -> opportunity (+d2, only if worked) -> confirmed (+d3, only if won)
 *   A deal counts only if confirmed on or before the confirmation deadline (2025: day -9.9).
 *   Invoice at confirmation (+ invoice lag); payment after a lognormal settlement delay.
 *
 * Common random numbers: every simulation draws one "universe" of candidate sponsors (arrival time and
 * all uniforms fixed), and every scenario / payment world filters the same universe. Differences
 * between scenarios therefore reflect the strategies, not simulation noise, and per-simulation Shapley
 * values are exact paired comparisons.
 */

// ---------------------------------------------------------------- types
export type Channel = "introduction" | "web_inbound";

export type Calibration = {
  festival_starts_at: string;
  channels: Record<Channel, {
    arrival_days: number[]; brands: number; brands_in_window: number; p_qualified: number;
    p_worked_given_qualified: number; p_cash_given_worked: number; p_inkind_given_worked: number; unworked_qualified: number;
  }>;
  first_touch_min_day: number; first_touch_max_day: number; last_winning_touch_day: number; confirmation_deadline_day: number;
  durations: { touch_to_qualified: number[]; qualified_to_opportunity: number[]; opportunity_to_confirmed: number[] };
  cash_values_inr: number[];
  historical: { cash_deals: number; cash_value_inr: number; confirmation_days: number[]; cash_wins: { opportunity_id: string; confirmed_day: number; value_inr: number }[] };
};

export type Tier = { id: string; label: string; capacity: number; price_inr: number; premium_price_inr?: number };

export const DEFAULT_TIERS: Tier[] = [
  { id: "title", label: "Title", capacity: 1, price_inr: 200000, premium_price_inr: 250000 },
  { id: "associate", label: "Associate", capacity: 1, price_inr: 150000, premium_price_inr: 175000 },
  { id: "major", label: "Major partnership", capacity: 6, price_inr: 125000 },
  { id: "flagship", label: "Flagship event", capacity: 8, price_inr: 100000 },
  { id: "event", label: "Regular event", capacity: 10, price_inr: 75000 },
  { id: "stall", label: "Activation stall", capacity: 8, price_inr: 50000 },
];

export type Levers = {
  /** S1: share of warm qualified brands that BAU leaves without an opportunity which now get one (0-1). */
  s1_recovery: number;
  /** S1: closing probability of recovered brands relative to worked brands (0-1). */
  s1_quality: number;
  /** S2: reduction in settlement delay from structured collection follow-up (0-1). */
  s2_reminder_effect: number;
  /** S2: require a cleared deposit before rights activate, for deals confirmed after s2_late_day. */
  s2_advance_pilot: boolean;
  s2_late_day: number;
  s2_deposit_share: number;
  /** S2: share of late deals that decline gated terms (deal lost). */
  s2_acceptance_loss: number;
  /** S2: extra reduction in the deposit's settlement delay because rights depend on it (0-1). Behavioural assumption. */
  s2_gating_effect: number;
  /** S3: uplift in new warm-referral prospects (introduction channel), e.g. 0.3 = +30%. */
  s3_referral_uplift: number;
  /** S4: uplift in new inbound prospects. */
  s4_inbound_uplift: number;
  /** S5: offer premium prices on tiers that have them. */
  s5_premium: boolean;
  s5_premium_acceptance: number;
  s5_renegotiation_days: number;
  /** S5: optional Rs 15k add-on on any package, sold only to buyers whose budget has room, up to a deliverable cap. */
  s5_addon: boolean;
  s5_addon_price: number;
  s5_addon_acceptance: number;
  s5_addon_cap: number;
  /** S6: campaign extension (12 -> 16 calendar weeks). Adds productive selling days before the BAU start. */
  s6_extension: boolean;
  s6_volume_uplift: number;
  s6_extra_productive_days: number;
};

export type Uncertainty = {
  /** Median days from invoice to payment (payment world). */
  median_delay_days: number;
  /** Lognormal sigma of the settlement delay. */
  sigma: number;
  /** Days from confirmation to invoice in every scenario. */
  invoice_lag_days: number;
  /** Which late deals decline gated advance terms. */
  rejection_bias: "random" | "slow_payers" | "high_value";
  /** Probability a confirmed deal later withdraws (forward-looking; 0 reproduces 2025 warm deals). */
  withdrawal_rate: number;
  /** Forward-looking signing deadline: deals must be confirmed at least this many days before the festival.
   *  An assumption (delivery lead time), not data; the 2025 reproduction uses 2025's own last confirmation. */
  signing_deadline_days: number;
};

/** In-kind policy: cash packages are allocated first; in-kind deals are accepted only on otherwise unsold stalls, at most this many. */
export const MAX_INKIND = 2;
export const INKIND_TIER = "stall";

export type ValueMode = "package" | "historical";

/** Workload assumptions (team-hours). Proposed estimates to validate with the team, not data. */
export type Effort = {
  /** Researching, contacting and screening each prospect that enters the pipeline, including ones that never qualify. */
  hours_per_prospect: number;
  /** Meetings, proposal, negotiation and contracting for each worked opportunity, won or lost. */
  hours_per_worked_opportunity: number;
  /** Invoice and payment follow-up for each confirmed cash deal. */
  hours_per_cash_deal_collection: number;
  /** Fixed programme effort per strategy when it is in the plan (setup once, plus weekly for the productive weeks). */
  programme: Record<"S1" | "S2" | "S3" | "S4" | "S5" | "S6", { setup: number; weekly: number }>;
  productive_weeks_plan: number;
  /** Team capacity per week (Budget & team page). */
  team_capacity_per_week: number;
};
export const DEFAULT_EFFORT: Effort = {
  hours_per_prospect: 0.5, hours_per_worked_opportunity: 4, hours_per_cash_deal_collection: 1,
  programme: { S1: { setup: 0, weekly: 2 }, S2: { setup: 0, weekly: 3 }, S3: { setup: 0, weekly: 4 }, S4: { setup: 20, weekly: 2 }, S5: { setup: 10, weekly: 0 }, S6: { setup: 10, weekly: 0 } },
  productive_weeks_plan: 14, team_capacity_per_week: 40,
};

export const OFF: Levers = {
  s1_recovery: 0, s1_quality: 0.75, s2_reminder_effect: 0, s2_advance_pilot: false, s2_late_day: -21, s2_deposit_share: 0.5,
  s2_acceptance_loss: 0.1, s2_gating_effect: 0, s3_referral_uplift: 0, s4_inbound_uplift: 0,
  s5_premium: false, s5_premium_acceptance: 0.5, s5_renegotiation_days: 7,
  s5_addon: false, s5_addon_price: 15000, s5_addon_acceptance: 0.4, s5_addon_cap: 10,
  s6_extension: false, s6_volume_uplift: 0, s6_extra_productive_days: 16,
};

export const BASE_PLAN: Levers = {
  ...OFF, s1_recovery: 0.5, s2_reminder_effect: 0.10, s3_referral_uplift: 0.3, s4_inbound_uplift: 0.25,
  s5_premium: false, s6_extension: true, s6_volume_uplift: 0.15,
};

export const STRETCH_PLAN: Levers = {
  // Deposit pilot and premium pricing are off by default (deposit: about Rs 0.1L in simulation; premium: 2025 budgets
  // top out at Rs 2L, below the Rs 2.5L title premium). Both stay available as optional settings.
  ...OFF, s1_recovery: 0.8, s2_reminder_effect: 0.25, s2_advance_pilot: false, s2_gating_effect: 0.25,
  s3_referral_uplift: 0.6, s4_inbound_uplift: 0.5, s5_premium: false, s5_addon: true, s6_extension: true, s6_volume_uplift: 0.25,
};

export const PAYMENT_WORLDS = [
  { id: "fast", label: "Fast payers", median_delay_days: 10 },
  { id: "moderate", label: "Moderate payers", median_delay_days: 30 },
  { id: "slow", label: "Slow payers", median_delay_days: 60 },
] as const;
export type WorldId = (typeof PAYMENT_WORLDS)[number]["id"];

export const DEFAULT_UNCERTAINTY: Omit<Uncertainty, "median_delay_days"> = {
  sigma: 0.6, invoice_lag_days: 0, rejection_bias: "random", withdrawal_rate: 0,
 signing_deadline_days: 10,
};

/** Which levers each strategy factor switches on (used for Shapley: a factor present = its plan values). */
export const FACTORS = ["S1", "S2", "S3", "S4", "S5", "S6"] as const;
export type Factor = (typeof FACTORS)[number];
const FACTOR_KEYS: Record<Factor, (keyof Levers)[]> = {
  S1: ["s1_recovery", "s1_quality"],
  S2: ["s2_reminder_effect", "s2_advance_pilot", "s2_late_day", "s2_deposit_share", "s2_acceptance_loss", "s2_gating_effect"],
  S3: ["s3_referral_uplift"],
  S4: ["s4_inbound_uplift"],
  S5: ["s5_premium", "s5_premium_acceptance", "s5_renegotiation_days", "s5_addon", "s5_addon_price", "s5_addon_acceptance", "s5_addon_cap"],
  S6: ["s6_extension", "s6_volume_uplift", "s6_extra_productive_days"],
};

export function leversFor(plan: Levers, active: Iterable<Factor>): Levers {
  const out: Levers = { ...OFF };
  for (const f of active) for (const k of FACTOR_KEYS[f]) (out as Record<string, unknown>)[k] = plan[k];
  return out;
}

// ---------------------------------------------------------------- random numbers
function mulberry32(seed: number) {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}
function normal(r: () => number) {
  const u = Math.max(r(), 1e-12), v = r();
  return Math.sqrt(-2 * Math.log(u)) * Math.cos(2 * Math.PI * v);
}
function pick(arr: number[], u: number) {
  return arr[Math.min(arr.length - 1, Math.floor(u * arr.length))];
}
/** Standard normal CDF (Abramowitz-Stegun), used to rank payers for the "slow payers decline" bias. */
function phi(z: number) {
  const t = 1 / (1 + 0.2316419 * Math.abs(z));
  const d = 0.3989423 * Math.exp((-z * z) / 2);
  const p = d * t * (0.3193815 + t * (-0.3565638 + t * (1.781478 + t * (-1.821256 + t * 1.330274))));
  return z > 0 ? 1 - p : p;
}

// ---------------------------------------------------------------- universe (one per simulation)
type Candidate = {
  channel: Channel; arrival: number; inExtension: boolean;
  uKeep: number; uQual: number; uWork: number; uOut: number; uBudget: number; uPremium: number; uAccept: number; uWithdraw: number;
  z: number; uAddon: number; d1: number; d2: number; d3: number;
};

/** Max rate multiplier the universe is drawn at; scenario rates are realised by thinning. */
const MAX_MULT = 3;

function channelRate(cal: Calibration, ch: Channel) {
  const span = Math.max(1, cal.first_touch_max_day - cal.first_touch_min_day);
  return cal.channels[ch].brands / span;
}

function poisson(mean: number, r: () => number) {
  if (mean > 30) return Math.max(0, Math.round(mean + Math.sqrt(mean) * normal(r)));
  const L = Math.exp(-mean);
  let k = 0, p = 1;
  do { k++; p *= r(); } while (p > L);
  return k - 1;
}

/**
 * Candidate sponsors for one simulation. In the BAU window, arrival days are resampled from the real
 * 2025 first-touch days (front-loaded, as observed) with +/-1 day jitter; in the extension window they
 * are spread evenly over the extra days. Drawn at MAX_MULT x the observed volume; scenarios thin it.
 */
function drawUniverse(cal: Calibration, seed: number, extensionDays: number): Candidate[] {
  const r = mulberry32(seed);
  const out: Candidate[] = [];
  const push = (ch: Channel, arrival: number, inExtension: boolean) => out.push({
    channel: ch, arrival, inExtension,
    uKeep: r(), uQual: r(), uWork: r(), uOut: r(), uBudget: r(), uPremium: r(), uAccept: r(), uWithdraw: r(),
    z: normal(r),
    d1: pick(cal.durations.touch_to_qualified, r()),
    d2: pick(cal.durations.qualified_to_opportunity, r()),
    d3: pick(cal.durations.opportunity_to_confirmed, r()),
    uAddon: r(),
  });
  for (const ch of ["introduction", "web_inbound"] as Channel[]) {
    const c = cal.channels[ch];
    if (!c || !c.arrival_days?.length) continue;
    const n = poisson(c.brands * MAX_MULT, r);
    for (let i = 0; i < n; i++) {
      const day = pick(c.arrival_days, r()) + (r() - 0.5) * 2;
      push(ch, Math.min(Math.max(day, cal.first_touch_min_day), cal.first_touch_max_day), false);
    }
    if (extensionDays > 0) {
      const m = poisson(channelRate(cal, ch) * MAX_MULT * extensionDays, r);
      for (let i = 0; i < m; i++) push(ch, cal.first_touch_min_day - r() * extensionDays, true);
    }
  }
  return out;
}

// ---------------------------------------------------------------- one scenario on one universe
export type SimResult = {
  cash_before_festival: number; confirmed_cash_value: number; cash_deals: number; inkind_deals: number; inkind_declined: number;
  missed_deadline: number; rejected_demand: number; rejected_demand_value: number; declined_gated_terms: number;
  recovered_deals: number; tier_sold: Record<string, number>; confirmed_days: number[];
  /** opportunities worked (incl. by S1), S1-recovered opportunities, and sold packages whose buyer had >= Rs 15k budget left over, by tier */
  worked: number; recovered_worked: number; slack15_by_tier: Record<string, number>; downgraded: number;
  prospects: number; qualified: number; addons: number;
  /** arrival day of each prospect, by channel (for pace thresholds) */
  arrivals: { introduction: number[]; web_inbound: number[] };
  /** workload spans as flat triples [kind, startDay, endDay]; kind 0 = prospect, 1 = worked opportunity, 2 = collection */
  spans: number[];
};

function runOne(cal: Calibration, universe: Candidate[], lv: Levers, un: Uncertainty, tiers: Tier[], mode: ValueMode): SimResult {
  // The 2025 reproduction keeps 2025's own last confirmation; forward-looking runs use the stated deadline.
  const deadline = mode === "historical" ? cal.confirmation_deadline_day : -un.signing_deadline_days;
  let inkindCandidates = 0;
  const span = Math.max(1, cal.first_touch_max_day - cal.first_touch_min_day);
  const res: SimResult = {
    cash_before_festival: 0, confirmed_cash_value: 0, cash_deals: 0, inkind_deals: 0, inkind_declined: 0, missed_deadline: 0,
    rejected_demand: 0, rejected_demand_value: 0, declined_gated_terms: 0, recovered_deals: 0, tier_sold: {}, confirmed_days: [],
    worked: 0, recovered_worked: 0, slack15_by_tier: {}, downgraded: 0, prospects: 0, qualified: 0, addons: 0, spans: [], arrivals: { introduction: [], web_inbound: [] },
  };
  const deals: { c: Candidate; tConf: number; budget: number }[] = [];

  for (const c of universe) {
    const mult = 1 + (c.channel === "introduction" ? lv.s3_referral_uplift : lv.s4_inbound_uplift);
    let keepProb: number;
    if (c.inExtension) {
      if (!lv.s6_extension || lv.s6_extra_productive_days <= 0) continue;
      // extension adds `s6_volume_uplift` x the BAU window's volume, spread over the extra productive days
      keepProb = (mult * lv.s6_volume_uplift * span / lv.s6_extra_productive_days) / MAX_MULT;
      if (c.arrival < cal.first_touch_min_day - lv.s6_extra_productive_days) continue;
    } else {
      keepProb = mult / MAX_MULT;
    }
    if (c.uKeep >= keepProb) continue;
    res.prospects++; res.spans.push(0, c.arrival, c.arrival);
    (res.arrivals as Record<string, number[]>)[c.channel]?.push(c.arrival);

    const p = cal.channels[c.channel];
    if (c.uQual >= p.p_qualified) continue;
    res.qualified++;
    const pw = p.p_worked_given_qualified;
    const pwS1 = pw + lv.s1_recovery * (1 - pw);
    if (c.uWork >= pwS1) continue;
    const recovered = c.uWork >= pw;
    res.worked++; if (recovered) res.recovered_worked++;
    res.spans.push(1, c.arrival + c.d1, Math.min(0, c.arrival + c.d1 + c.d2 + c.d3));
    const pCash = p.p_cash_given_worked * (recovered ? lv.s1_quality : 1);
    const tConf = c.arrival + c.d1 + c.d2 + c.d3;
    if (c.uOut >= pCash) {
      if (c.uOut < pCash + p.p_inkind_given_worked && tConf <= deadline) inkindCandidates++;
      continue;
    }
    if (tConf > deadline) { res.missed_deadline++; continue; }
    if (c.uWithdraw < un.withdrawal_rate) continue;
    if (recovered) res.recovered_deals++;
    deals.push({ c, tConf, budget: pick(cal.cash_values_inr, c.uBudget) });
  }

  deals.sort((a, b) => a.tConf - b.tConf);
  const remaining = new Map(tiers.map((t) => [t.id, t.capacity]));
  const byPrice = [...tiers].sort((a, b) => b.price_inr - a.price_inr);

  for (const d of deals) {
    let tConf = d.tConf;
    // S2 advance pilot: late deals must accept gated terms; decline decided before a package is reserved
    const gated = lv.s2_advance_pilot && tConf > lv.s2_late_day;
    if (gated) {
      const declineScore = un.rejection_bias === "slow_payers" ? phi(d.c.z)
        : un.rejection_bias === "high_value" ? d.c.uBudget : d.c.uAccept;
      if (declineScore >= 1 - lv.s2_acceptance_loss) { res.declined_gated_terms++; continue; }
    }
    let value: number;
    if (mode === "historical") {
      value = d.budget;
    } else {
      const tier = byPrice.find((t) => (remaining.get(t.id) ?? 0) > 0 && t.price_inr <= d.budget);
      if (!tier) { res.rejected_demand++; res.rejected_demand_value += d.budget; continue; }
      value = tier.price_inr;
      // Premium only for sponsors whose budget covers it (2025 budgets top out at Rs 2L, so the title premium never sells).
      if (lv.s5_premium && tier.premium_price_inr && d.budget >= tier.premium_price_inr) {
        if (d.c.uPremium < lv.s5_premium_acceptance) value = tier.premium_price_inr;
        else tConf += lv.s5_renegotiation_days;  // declined premium: renegotiate down to standard
        if (tConf > deadline) { res.missed_deadline++; continue; }
      }
      if (d.budget - tier.price_inr >= 15000) res.slack15_by_tier[tier.id] = (res.slack15_by_tier[tier.id] ?? 0) + 1;
      if (byPrice.find((t) => t.price_inr <= d.budget) !== tier) res.downgraded++;
      remaining.set(tier.id, (remaining.get(tier.id) ?? 0) - 1);
      res.tier_sold[tier.id] = (res.tier_sold[tier.id] ?? 0) + 1;
    }
    // S5 add-on: buyers whose budget has room after the package, first come first served, up to the deliverable cap
    if (mode === "package" && lv.s5_addon && res.addons < lv.s5_addon_cap && d.budget - value >= lv.s5_addon_price && d.c.uAddon < lv.s5_addon_acceptance) {
      value += lv.s5_addon_price; res.addons++;
    }
    res.cash_deals++;
    res.confirmed_cash_value += value;
    res.confirmed_days.push(tConf);

    // payment: one sponsor-level delay draw (instalments correlated), shared across payment worlds via z
    const invoice = tConf + un.invoice_lag_days;
    const delay = Math.exp(Math.log(un.median_delay_days) + un.sigma * d.c.z) * (1 - lv.s2_reminder_effect);
    res.spans.push(2, Math.min(invoice, 0), Math.min(invoice + delay, 0));
    if (gated) {
      const depDelay = delay * (1 - lv.s2_gating_effect);
      if (invoice + depDelay < 0) res.cash_before_festival += lv.s2_deposit_share * value;
      if (invoice + delay < 0) res.cash_before_festival += (1 - lv.s2_deposit_share) * value;
    } else if (invoice + delay < 0) {
      res.cash_before_festival += value;
    }
  }
  // In-kind: the 2025 reproduction counts every in-kind deal; the plan accepts at most MAX_INKIND, on stalls cash left unsold.
  res.inkind_deals = mode === "historical" ? inkindCandidates
    : Math.min(inkindCandidates, MAX_INKIND, Math.max(0, remaining.get(INKIND_TIER) ?? 0));
  res.inkind_declined = inkindCandidates - res.inkind_deals;
  return res;
}

/** Test/inspection helper: per-simulation results for one scenario (same universes as runForecast). */
export function simulateScenario(cal: Calibration, lv: Levers, un: Uncertainty, opts: { tiers?: Tier[]; mode?: ValueMode; sims?: number; seed?: number; extensionDays?: number } = {}): SimResult[] {
  const sims = opts.sims ?? 200, seed = opts.seed ?? 20250412;
  return Array.from({ length: sims }, (_, i) =>
    runOne(cal, drawUniverse(cal, seed + i * 7919, opts.extensionDays ?? lv.s6_extra_productive_days), lv, un, opts.tiers ?? DEFAULT_TIERS, opts.mode ?? "package"));
}

// ---------------------------------------------------------------- summaries
function q(sorted: number[], p: number) {
  if (!sorted.length) return 0;
  const i = (sorted.length - 1) * p, lo = Math.floor(i), hi = Math.ceil(i);
  return sorted[lo] + (sorted[hi] - sorted[lo]) * (i - lo);
}
export type Dist = { mean: number; p10: number; p50: number; p90: number };
function dist(xs: number[]): Dist {
  const s = [...xs].sort((a, b) => a - b);
  return { mean: xs.reduce((a, b) => a + b, 0) / Math.max(1, xs.length), p10: q(s, 0.1), p50: q(s, 0.5), p90: q(s, 0.9) };
}

export type ScenarioSummary = {
  cash_before_festival: Dist; confirmed_cash_value: Dist; cash_deals: Dist;
  mean_inkind_deals: number; mean_missed_deadline: number; mean_rejected_demand: number; mean_rejected_demand_value: number;
  mean_declined_gated_terms: number; mean_recovered_deals: number; mean_downgraded: number; mean_addons: number;
  mean_prospects: number; mean_worked: number;
  tier_utilisation: { id: string; label: string; capacity: number; mean_sold: number }[];
  confirmation_day_median: number;
  workload?: Workload;
};

function summarise(rs: SimResult[], tiers: Tier[], mode: ValueMode): ScenarioSummary {
  const avg = (f: (r: SimResult) => number) => rs.reduce((a, r) => a + f(r), 0) / Math.max(1, rs.length);
  const days = rs.flatMap((r) => r.confirmed_days).sort((a, b) => a - b);
  return {
    cash_before_festival: dist(rs.map((r) => r.cash_before_festival)),
    confirmed_cash_value: dist(rs.map((r) => r.confirmed_cash_value)),
    cash_deals: dist(rs.map((r) => r.cash_deals)),
    mean_inkind_deals: avg((r) => r.inkind_deals), mean_missed_deadline: avg((r) => r.missed_deadline),
    mean_rejected_demand: avg((r) => r.rejected_demand), mean_rejected_demand_value: avg((r) => r.rejected_demand_value),
    mean_declined_gated_terms: avg((r) => r.declined_gated_terms), mean_recovered_deals: avg((r) => r.recovered_deals),
    mean_downgraded: avg((r) => r.downgraded), mean_addons: avg((r) => r.addons),
    mean_prospects: avg((r) => r.prospects), mean_worked: avg((r) => r.worked),
    tier_utilisation: mode === "package" ? tiers.map((t) => ({ id: t.id, label: t.label, capacity: t.capacity, mean_sold: avg((r) => r.tier_sold[t.id] ?? 0) })) : [],
    confirmation_day_median: q(days, 0.5),
  };
}

// ---------------------------------------------------------------- workload
export type Workload = {
  capacity_per_week: number;
  total_hours: Dist;
  by_kind_total: { prospecting: number; sales: number; collections: number; programme: number };
  weeks: { week_start_day: number; mean: number; p90: number; prospecting: number; sales: number; collections: number; programme: number }[];
  peak_week_mean: number; peak_week_p90: number;
  /** Average number of weeks per simulation in which the load exceeds capacity, and share of simulations with at least one. */
  weeks_over_capacity_mean: number; share_sims_over_capacity: number;
  peak_collections_week_mean: number;
};

/** Weekly team-hours for one scenario: variable effort from the simulated spans plus fixed programme effort. */
function workload(rs: SimResult[], effort: Effort, active: Factor[], startDay: number): Workload {
  const w0 = Math.floor(startDay / 7), nW = Math.max(1, -w0);
  const idx = (day: number) => Math.min(nW - 1, Math.max(0, Math.floor(day / 7) - w0));
  const progWeekly = active.reduce((a, f) => a + effort.programme[f].weekly, 0) * Math.min(1, effort.productive_weeks_plan / nW);
  const progSetup = active.reduce((a, f) => a + effort.programme[f].setup, 0);
  const kinds = [effort.hours_per_prospect, effort.hours_per_worked_opportunity, effort.hours_per_cash_deal_collection];
  const perSim: number[][] = [], byKind = [new Array(nW).fill(0), new Array(nW).fill(0), new Array(nW).fill(0)];
  for (const r of rs) {
    const load = new Array(nW).fill(progWeekly);
    const setupWeeks = Math.min(3, nW);  // setup is spread over the first three weeks
    for (let w = 0; w < setupWeeks; w++) load[w] += progSetup / setupWeeks;
    for (let i = 0; i < r.spans.length; i += 3) {
      const k = r.spans[i], a = r.spans[i + 1], b = r.spans[i + 2], h = kinds[k];
      if (!h) continue;
      if (b - a < 1) { load[idx(a)] += h; byKind[k][idx(a)] += h; continue; }
      // spread evenly over the days the item is active
      for (let d = a; d < b; d += 1) {
        const part = (h * Math.min(1, b - d)) / (b - a);
        load[idx(d)] += part; byKind[k][idx(d)] += part;
      }
    }
    perSim.push(load);
  }
  const n = Math.max(1, rs.length), cap = effort.team_capacity_per_week;
  const weeks = Array.from({ length: nW }, (_, w) => {
    const col = perSim.map((l) => l[w]).sort((a, b) => a - b);
    return { week_start_day: (w0 + w) * 7, mean: col.reduce((a, b) => a + b, 0) / n, p90: q(col, 0.9),
      prospecting: byKind[0][w] / n, sales: byKind[1][w] / n, collections: byKind[2][w] / n, programme: progWeekly + (w < Math.min(3, nW) ? progSetup / Math.min(3, nW) : 0) };
  });
  const totals = perSim.map((l) => l.reduce((a, b) => a + b, 0));
  const over = perSim.map((l) => l.filter((x) => x > cap).length);
  return {
    capacity_per_week: cap, total_hours: dist(totals),
    by_kind_total: { prospecting: byKind[0].reduce((a, b) => a + b, 0) / n, sales: byKind[1].reduce((a, b) => a + b, 0) / n,
      collections: byKind[2].reduce((a, b) => a + b, 0) / n, programme: progWeekly * nW + progSetup },
    weeks, peak_week_mean: Math.max(...weeks.map((w) => w.mean)), peak_week_p90: q(perSim.map((l) => Math.max(...l)).sort((a, b) => a - b), 0.9),
    weeks_over_capacity_mean: over.reduce((a, b) => a + b, 0) / n, share_sims_over_capacity: over.filter((x) => x > 0).length / n,
    peak_collections_week_mean: Math.max(...weeks.map((w) => w.collections)),
  };
}

/** Strategies switched on in a plan (programme hours are charged only for these). */
export function activeFactors(plan: Levers): Factor[] {
  const on: Record<Factor, boolean> = {
    S1: plan.s1_recovery > 0, S2: plan.s2_reminder_effect > 0 || plan.s2_advance_pilot, S3: plan.s3_referral_uplift > 0,
    S4: plan.s4_inbound_uplift > 0, S5: plan.s5_premium || plan.s5_addon, S6: plan.s6_extension,
  };
  return FACTORS.filter((f) => on[f]);
}

// ---------------------------------------------------------------- public API
export type ForecastInput = {
  calibration: Calibration;
  base: Levers; stretch: Levers;
  uncertainty?: Partial<Omit<Uncertainty, "median_delay_days">>;
  worlds?: { id: string; label: string; median_delay_days: number }[];
  tiers?: Tier[];
  sims?: number; seed?: number;
  effort?: Partial<Effort>;
  /** Run the stress tests (extra scenario runs). Default true. */
  sensitivities?: boolean;
};

export type ShapleyRow = {
  factor: Factor; mean: number; p10: number; p90: number; share_of_uplift: number;
  /** Shapley share of the extra prospects, worked opportunities and cash deals (mean per simulation). */
  extra_prospects: number; extra_worked: number; extra_deals: number;
};
export type WorldResult = {
  world: string; label: string; median_delay_days: number;
  bau: ScenarioSummary; base: ScenarioSummary; stretch: ScenarioSummary;
  shapley_base: ShapleyRow[]; shapley_stretch: ShapleyRow[];
  uplift_base: Dist; uplift_stretch: Dist;
};

export type RankingRow = {
  factor: Factor; name: string; hours: number; programme_hours: number; variable_hours: number;
  contribution_by_world: Record<string, number>; cash_per_hour_by_world: Record<string, number | null>;
  worst_case_contribution: number; central_cash_per_hour: number | null; worst_world_cash_per_hour: number | null;
  max_regret_per_hour: number | null;
  classification: "robust" | "conditional" | "experimental" | "deprioritised"; reason: string; saturation_note?: string;
};

export type Sensitivities = {
  reminder_effect: { effect: number; base_p50: Record<string, number>; stretch_p50: Record<string, number> }[];
  addon_acceptance: { acceptance: number; stretch_p50: number; stretch_confirmed_mean: number; addons_mean: number }[];
  acquisition_at_saturation: { label: string; p50: Record<string, number>; confirmed_mean: number; turned_away: number }[];
  signing_deadline: { days_before: number; base_p50: Record<string, number>; stretch_p50: Record<string, number> }[];
  effort_per_opportunity: { hours: number; bau_total: number; base_total: number; stretch_total: number;
    base_peak_p90: number; stretch_peak_p90: number; stretch_weeks_over_capacity: number }[];
};

export type ForecastOutput = {
  sims: number; seed: number; effort: Effort;
  calibration_check: { simulated_cash_deals: Dist; simulated_cash_value: Dist; historical_cash_deals: number; historical_cash_value_inr: number;
                       simulated_confirmation_day_median: number; historical_confirmation_day_median: number; package_basis_bau_value: Dist };
  worlds: WorldResult[];
  ranking_base: RankingRow[]; ranking_stretch: RankingRow[];
  /** Attributed variable hours add up to (plan - business as usual) variable hours: no double counting. */
  effort_reconciliation: { plan: "base" | "stretch"; attributed_variable_hours: number; plan_minus_bau_variable_hours: number }[];
  sensitivities: Sensitivities | null;
  deterministic_sensitivity: { delay_days: number; cash_before_festival_inr: number }[];
  /** experimental_inr = list price + premiums and add-ons only where a plan switches them on. */
  ceilings: { packages: number; list_price_inr: number; premium_price_inr: number; addon_capacity_inr: number; experimental_inr: number };
  assumptions: Record<string, unknown>;
};

export const FACTOR_NAMES: Record<Factor, string> = {
  S1: "Qualified-to-proposal conversion", S2: "Cash-first contracting and collection", S3: "Warm referral expansion",
  S4: "Inbound sponsorship engine", S5: "Value-based packaging (premiums and add-on)", S6: "Campaign extension (12 to 16 weeks)",
};

const factorial = (n: number): number => (n <= 1 ? 1 : n * factorial(n - 1));
function popcount(x: number) { let c = 0; while (x) { c += x & 1; x >>= 1; } return c; }

const METRICS = ["cash", "prospects", "worked", "deals"] as const;
const metricOf = (r: SimResult, m: (typeof METRICS)[number]) =>
  m === "cash" ? r.cash_before_festival : m === "prospects" ? r.prospects : m === "worked" ? r.worked : r.cash_deals;

/** Exact Shapley over all 2^6 subsets, per simulation (paired), on pre-festival cash and on workload drivers. */
function shapley(cal: Calibration, universes: Candidate[][], plan: Levers, un: Uncertainty, tiers: Tier[]) {
  const n = FACTORS.length, sims = universes.length, full = (1 << n) - 1;
  const values: Record<string, number[][]> = Object.fromEntries(METRICS.map((m) => [m, []]));
  const keep: Record<number, SimResult[]> = {};
  for (let mask = 0; mask <= full; mask++) {
    const lv = leversFor(plan, FACTORS.filter((_, i) => mask & (1 << i)));
    const rs = universes.map((u) => runOne(cal, u, lv, un, tiers, "package"));
    for (const m of METRICS) values[m][mask] = rs.map((r) => metricOf(r, m));
    if (mask === 0 || mask === full) keep[mask] = rs;
  }
  const per: Record<string, number[][]> = Object.fromEntries(METRICS.map((m) => [m, FACTORS.map(() => new Array(sims).fill(0))]));
  for (let i = 0; i < n; i++) for (let mask = 0; mask <= full; mask++) {
    if (mask & (1 << i)) continue;
    const k = popcount(mask), w = (factorial(k) * factorial(n - k - 1)) / factorial(n);
    for (const m of METRICS) {
      const withI = values[m][mask | (1 << i)], without = values[m][mask], acc = per[m][i];
      for (let s = 0; s < sims; s++) acc[s] += w * (withI[s] - without[s]);
    }
  }
  const mean = (xs: number[]) => xs.reduce((a, b) => a + b, 0) / Math.max(1, xs.length);
  const uplift = values.cash[full].map((v, s) => v - values.cash[0][s]);
  const meanUplift = mean(uplift);
  const rows: ShapleyRow[] = FACTORS.map((f, i) => {
    const d = dist(per.cash[i]);
    return { factor: f, mean: d.mean, p10: d.p10, p90: d.p90, share_of_uplift: meanUplift ? d.mean / meanUplift : 0,
      extra_prospects: mean(per.prospects[i]), extra_worked: mean(per.worked[i]), extra_deals: mean(per.deals[i]) };
  });
  return { rows, uplift: dist(uplift), bauRuns: keep[0], planRuns: keep[full] };
}

const variableHours = (e: Effort, p: number, w: number, d: number) =>
  e.hours_per_prospect * p + e.hours_per_worked_opportunity * w + e.hours_per_cash_deal_collection * d;


function rank(worlds: WorldResult[], which: "base" | "stretch", plan: Levers, effort: Effort, saturated: boolean): RankingRow[] {
  const central = worlds.find((w) => w.world === "moderate") ?? worlds[Math.floor(worlds.length / 2)];
  const totalUplift = (w: WorldResult) => (which === "base" ? w.uplift_base.mean : w.uplift_stretch.mean);
  const active = new Set(activeFactors(plan));
  const rows = FACTORS.map((f) => {
    const pr = effort.programme[f];
    const programme_hours = active.has(f) ? pr.setup + pr.weekly * effort.productive_weeks_plan : 0;
    const c = (which === "base" ? central.shapley_base : central.shapley_stretch).find((r) => r.factor === f)!;
    const variable_hours = variableHours(effort, c.extra_prospects, c.extra_worked, c.extra_deals);
    const hours = programme_hours + variable_hours;
    const contribution_by_world: Record<string, number> = {};
    const cash_per_hour_by_world: Record<string, number | null> = {};
    for (const w of worlds) {
      const row = (which === "base" ? w.shapley_base : w.shapley_stretch).find((r) => r.factor === f)!;
      contribution_by_world[w.world] = row.mean;
      cash_per_hour_by_world[w.world] = hours > 0.5 ? row.mean / hours : null;
    }
    return { factor: f, name: FACTOR_NAMES[f], hours, programme_hours, variable_hours, contribution_by_world, cash_per_hour_by_world } as RankingRow;
  });
  const medianHours = [...rows.map((x) => x.hours)].sort((a, b) => a - b)[Math.floor(rows.length / 2)];
  for (const r of rows) {
    let maxRegret: number | null = null;
    for (const w of worlds) {
      const effs = rows.map((x) => x.cash_per_hour_by_world[w.world]).filter((x): x is number => x !== null);
      const own = r.cash_per_hour_by_world[w.world];
      if (own === null || !effs.length) continue;
      const reg = Math.max(...effs) - own;
      maxRegret = maxRegret === null ? reg : Math.max(maxRegret, reg);
    }
    r.max_regret_per_hour = maxRegret;
    r.worst_case_contribution = Math.min(...Object.values(r.contribution_by_world));
    r.central_cash_per_hour = r.cash_per_hour_by_world[central.world];
    const perHour = Object.values(r.cash_per_hour_by_world).filter((x): x is number => x !== null);
    r.worst_world_cash_per_hour = perHour.length ? Math.min(...perHour) : null;
    const shares = worlds.map((w) => (totalUplift(w) > 0 ? r.contribution_by_world[w.world] / totalUplift(w) : 0));
    const positiveAll = worlds.every((w) => r.contribution_by_world[w.world] > 0);
    const material = shares.every((s) => s >= 0.05);
    const centralPos = r.contribution_by_world[central.world] > 0;
    if (!active.has(r.factor)) {
      r.classification = "deprioritised"; r.reason = "Switched off in this plan.";
    } else if (positiveAll && material) {
      r.classification = "robust"; r.reason = "Robust to payment speed: adds pre-festival cash in every payment world and at least 5% of the uplift in each (5% is a judgement call). Not robust to its own effect assumption being wrong.";
    } else if (centralPos && shares.some((s) => s >= 0.05)) {
      r.classification = "conditional"; r.reason = "Valuable in some payment worlds but small or negative in others.";
    } else if (centralPos && r.hours <= medianHours) {
      r.classification = "experimental"; r.reason = "Small but positive contribution at low cost: worth a capped test.";
    } else {
      r.classification = "deprioritised";
      r.reason = centralPos ? "Small contribution relative to the hours it needs." : "No positive contribution in the central payment world.";
    }
    if (r.factor === "S5" && active.has("S5")) r.reason += " Hours exclude fulfilling add-on deliverables.";
    if (saturated && ["S1", "S3", "S4", "S6"].includes(r.factor) && active.has(r.factor)) {
      r.saturation_note = "Package inventory is nearly sold out in this plan, so some of the extra demand these strategies create is turned away.";
    }
  }
  // Minimax regret: lowest worst-case shortfall per team-hour first; strategies switched off in the plan go last.
  return rows.sort((a, b) => Number(!active.has(a.factor)) - Number(!active.has(b.factor))
    || (a.max_regret_per_hour ?? Infinity) - (b.max_regret_per_hour ?? Infinity)
    || (b.central_cash_per_hour ?? -Infinity) - (a.central_cash_per_hour ?? -Infinity));
}

export function runForecast(input: ForecastInput): ForecastOutput {
  const cal = input.calibration;
  const tiers = input.tiers ?? DEFAULT_TIERS;
  const sims = input.sims ?? 400;
  const seed = input.seed ?? 20250412;
  const worlds = input.worlds ?? PAYMENT_WORLDS.map((w) => ({ ...w }));
  const effort: Effort = { ...DEFAULT_EFFORT, ...input.effort, programme: { ...DEFAULT_EFFORT.programme, ...input.effort?.programme } };
  const extDays = Math.max(input.base.s6_extra_productive_days, input.stretch.s6_extra_productive_days, 0);
  const universes = Array.from({ length: sims }, (_, i) => drawUniverse(cal, seed + i * 7919, extDays));
  const unBase: Omit<Uncertainty, "median_delay_days"> = { ...DEFAULT_UNCERTAINTY, ...input.uncertainty };
  const start = (lv: Levers) => cal.first_touch_min_day - (lv.s6_extension ? lv.s6_extra_productive_days : 0);

  // Calibration check: BAU with 2025's actual deal values must reproduce 2025 (not forced; reported).
  const calRuns = universes.map((u) => runOne(cal, u, OFF, { ...unBase, median_delay_days: 30 }, tiers, "historical"));
  const pkgRuns = universes.map((u) => runOne(cal, u, OFF, { ...unBase, median_delay_days: 30 }, tiers, "package"));
  const calDays = calRuns.flatMap((r) => r.confirmed_days).sort((a, b) => a - b);
  const histDays = [...cal.historical.confirmation_days].sort((a, b) => a - b);

  const raw: Record<string, { bau: SimResult[]; base: SimResult[]; stretch: SimResult[] }> = {};
  const worldResults: WorldResult[] = worlds.map((w) => {
    const un: Uncertainty = { ...unBase, median_delay_days: w.median_delay_days };
    const sb = shapley(cal, universes, input.base, un, tiers);
    const ss = shapley(cal, universes, input.stretch, un, tiers);
    raw[w.id] = { bau: sb.bauRuns, base: sb.planRuns, stretch: ss.planRuns };
    const withLoad = (rs: SimResult[], lv: Levers) => ({ ...summarise(rs, tiers, "package"), workload: workload(rs, effort, activeFactors(lv), start(lv)) });
    return {
      world: w.id, label: w.label, median_delay_days: w.median_delay_days,
      bau: withLoad(sb.bauRuns, OFF), base: withLoad(sb.planRuns, input.base), stretch: withLoad(ss.planRuns, input.stretch),
      shapley_base: sb.rows, shapley_stretch: ss.rows, uplift_base: sb.uplift, uplift_stretch: ss.uplift,
    };
  });

  const capacity = tiers.reduce((a, t) => a + t.capacity, 0);
  const util = (s: ScenarioSummary) => s.tier_utilisation.reduce((a, t) => a + t.mean_sold, 0) / Math.max(1, capacity);
  const central = worldResults.find((w) => w.world === "moderate") ?? worldResults[0];
  const centralId = central.world;

  const avgVar = (rs: SimResult[]) => rs.reduce((a, r) => a + variableHours(effort, r.prospects, r.worked, r.cash_deals), 0) / Math.max(1, rs.length);
  const effort_reconciliation = (["base", "stretch"] as const).map((plan) => ({
    plan,
    attributed_variable_hours: (plan === "base" ? central.shapley_base : central.shapley_stretch)
      .reduce((a, r) => a + variableHours(effort, r.extra_prospects, r.extra_worked, r.extra_deals), 0),
    plan_minus_bau_variable_hours: avgVar(raw[centralId][plan]) - avgVar(raw[centralId].bau),
  }));

  let sensitivities: Sensitivities | null = null;
  if (input.sensitivities !== false) {
    const runAll = (lv: Levers, w: { median_delay_days: number }) =>
      universes.map((u) => runOne(cal, u, lv, { ...unBase, median_delay_days: w.median_delay_days }, tiers, "package"));
    const p50 = (rs: SimResult[]) => dist(rs.map((r) => r.cash_before_festival)).p50;
    const byWorld = (lv: Levers) => Object.fromEntries(worlds.map((w) => [w.id, p50(runAll(lv, w))]));
    const cw = worlds.find((w) => w.id === centralId)!;
    const mean = (rs: SimResult[], f: (r: SimResult) => number) => rs.reduce((a, r) => a + f(r), 0) / Math.max(1, rs.length);
    const acq = [
      { label: "Stretch plan", lv: input.stretch },
      { label: "Stretch without S3", lv: { ...input.stretch, s3_referral_uplift: 0 } },
      { label: "Stretch without S4", lv: { ...input.stretch, s4_inbound_uplift: 0 } },
      { label: "Stretch without S3 and S4", lv: { ...input.stretch, s3_referral_uplift: 0, s4_inbound_uplift: 0 } },
    ];
    sensitivities = {
      reminder_effect: [0, 0.1, 0.25].map((effect) => ({
        effect, base_p50: byWorld({ ...input.base, s2_reminder_effect: effect }), stretch_p50: byWorld({ ...input.stretch, s2_reminder_effect: effect }),
      })),
      signing_deadline: [10, 5, 3].map((days_before) => {
        const byWorldUn = (lv: Levers) => Object.fromEntries(worlds.map((w) => [w.id,
          p50(universes.map((u) => runOne(cal, u, lv, { ...unBase, signing_deadline_days: days_before, median_delay_days: w.median_delay_days }, tiers, "package")))]));
        return { days_before, base_p50: byWorldUn(input.base), stretch_p50: byWorldUn(input.stretch) };
      }),
      addon_acceptance: [0, 0.4, 0.6].map((acceptance) => {
        const rs = runAll({ ...input.stretch, s5_addon: acceptance > 0, s5_addon_acceptance: acceptance }, cw);
        return { acceptance, stretch_p50: p50(rs), stretch_confirmed_mean: mean(rs, (r) => r.confirmed_cash_value), addons_mean: mean(rs, (r) => r.addons) };
      }),
      acquisition_at_saturation: acq.map(({ label, lv }) => {
        const rs = runAll(lv, cw);
        return { label, p50: byWorld(lv), confirmed_mean: mean(rs, (r) => r.confirmed_cash_value), turned_away: mean(rs, (r) => r.rejected_demand) };
      }),
      effort_per_opportunity: [2, 4, 8].map((h) => {
        const e = { ...effort, hours_per_worked_opportunity: h };
        const wl = (rs: SimResult[], lv: Levers) => workload(rs, e, activeFactors(lv), start(lv));
        const b = wl(raw[centralId].base, input.base), st = wl(raw[centralId].stretch, input.stretch);
        return { hours: h, bau_total: wl(raw[centralId].bau, OFF).total_hours.mean, base_total: b.total_hours.mean, stretch_total: st.total_hours.mean,
          base_peak_p90: b.peak_week_p90, stretch_peak_p90: st.peak_week_p90, stretch_weeks_over_capacity: st.weeks_over_capacity_mean };
      }),
    };
  }

  const fixed = [0, 7, 14, 21, 30, 45, 60].map((d) => ({
    delay_days: d,
    cash_before_festival_inr: cal.historical.cash_wins.filter((w) => w.confirmed_day + d < 0).reduce((a, w) => a + w.value_inr, 0),
  }));
  const listCeiling = tiers.reduce((a, t) => a + t.capacity * t.price_inr, 0);
  const premiumCeiling = tiers.reduce((a, t) => a + t.capacity * (t.premium_price_inr ?? t.price_inr), 0);
  const anyPremium = input.base.s5_premium || input.stretch.s5_premium;
  const addonLv = input.stretch.s5_addon ? input.stretch : input.base.s5_addon ? input.base : null;
  const addonCeiling = addonLv ? addonLv.s5_addon_cap * addonLv.s5_addon_price : 0;

  return {
    sims, seed, effort,
    calibration_check: {
      simulated_cash_deals: dist(calRuns.map((r) => r.cash_deals)), simulated_cash_value: dist(calRuns.map((r) => r.confirmed_cash_value)),
      historical_cash_deals: cal.historical.cash_deals, historical_cash_value_inr: cal.historical.cash_value_inr,
      simulated_confirmation_day_median: q(calDays, 0.5), historical_confirmation_day_median: q(histDays, 0.5),
      package_basis_bau_value: dist(pkgRuns.map((r) => r.confirmed_cash_value)),
    },
    worlds: worldResults,
    ranking_base: rank(worldResults, "base", input.base, effort, util(central.base) >= 0.9),
    ranking_stretch: rank(worldResults, "stretch", input.stretch, effort, util(central.stretch) >= 0.9),
    effort_reconciliation, sensitivities,
    deterministic_sensitivity: fixed,
    ceilings: {
      packages: capacity,
      list_price_inr: listCeiling, premium_price_inr: premiumCeiling, addon_capacity_inr: addonCeiling,
      experimental_inr: (anyPremium ? premiumCeiling : listCeiling) + addonCeiling,
    },
    assumptions: {
      warm_channels_only: "Cold outreach produced no surviving deal in 2025 and is not a modelled revenue source.",
      confirmation_deadline_day: cal.confirmation_deadline_day,
      payment_delay: "Lognormal per sponsor; same draw across payment worlds and instalments.",
      deal_value_basis: "Each sponsor's budget is drawn from 2025 cash deal values; it buys the most expensive available package its budget covers, first come first served. Calibration check uses the raw 2025 values instead.",
      bau: "12 weeks, 2025 funnel rates, full invoice due at confirmation, invoice lag as set, no collection improvement.",
      add_on: "Offered on any package; bought only when the sponsor's budget has room and it is accepted; capped by deliverables. Fulfilment cost is not modelled.",
      premium: "Off by default. When on, sold only to sponsors whose budget covers the premium price; 2025 budgets top out at Rs 2L, so the Rs 2.5L title premium cannot sell.",
      in_kind: `Cash packages are allocated first; in-kind deals are accepted only on unsold stalls, at most ${MAX_INKIND}. In-kind never counts as cash.`,
      signing_deadline: `Deals must sign at least ${unBase.signing_deadline_days} days before the festival (delivery lead time; an assumption). The 2025 reproduction uses 2025's own last confirmation.`,
      staffing: "Forecasts assume the simulated workload gets staffed. Team capacity is checked, not enforced: a plan with frequent overload needs extra hours to deliver its figures.",
      budget_and_allocations: "Strategy effects are assumptions set on this page. The acquisition budget and individual team allocations do not change them; only total weekly team hours feed the capacity check.",
      deposit_pilot: "Off by default: in simulation it added about Rs 0.1L. Model-tested only, not tested with sponsors.",
      workload: "Variable hours (per prospect, per worked opportunity, per cash deal) are attributed to strategies by Shapley; weekly capacity is checked on simulated workload, not on the attribution.",
      sigma: unBase.sigma, invoice_lag_days: unBase.invoice_lag_days, rejection_bias: unBase.rejection_bias, withdrawal_rate: unBase.withdrawal_rate,
    },
  };
}
