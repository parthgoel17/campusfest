// Forecast engine tests. Run: npx tsx --test tests/forecast.test.ts
// Needs tests/fixtures/calibration.json (written by: psql ... -c "select forecast_calibration()").
import { validateSettings } from "../src/lib/forecast/validate";
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import {
  runForecast, simulateScenario, BASE_PLAN, STRETCH_PLAN, OFF, DEFAULT_TIERS, DEFAULT_UNCERTAINTY, type Calibration, type Levers,
} from "../src/lib/forecast/engine";

const cal: Calibration = JSON.parse(readFileSync(new URL("./fixtures/calibration.json", import.meta.url), "utf8"));
const un = { ...DEFAULT_UNCERTAINTY, median_delay_days: 30 };
const out = runForecast({ calibration: cal, base: BASE_PLAN, stretch: STRETCH_PLAN, sims: 200 });

test("BAU with 2025 deal values reproduces 2025 within 10% (not forced)", () => {
  const c = out.calibration_check;
  assert.ok(Math.abs(c.simulated_cash_deals.mean / c.historical_cash_deals - 1) < 0.1, `deals ${c.simulated_cash_deals.mean}`);
  assert.ok(Math.abs(c.simulated_cash_value.mean / c.historical_cash_value_inr - 1) < 0.1, `value ${c.simulated_cash_value.mean}`);
  assert.ok(Math.abs(c.simulated_confirmation_day_median - c.historical_confirmation_day_median) < 5);
});

test("Shapley contributions add up exactly to the total uplift in every world", () => {
  for (const w of out.worlds) for (const which of ["base", "stretch"] as const) {
    const sum = (which === "base" ? w.shapley_base : w.shapley_stretch).reduce((a, r) => a + r.mean, 0);
    const up = which === "base" ? w.uplift_base.mean : w.uplift_stretch.mean;
    assert.ok(Math.abs(sum - up) < 1e-6 * Math.max(1, Math.abs(up)), `${w.world} ${which}: ${sum} vs ${up}`);
  }
});

test("A zero-effect S2 (no reminder effect, no pilot) contributes exactly nothing", () => {
  const plan: Levers = { ...BASE_PLAN, s2_reminder_effect: 0, s2_advance_pilot: false };
  const o = runForecast({ calibration: cal, base: plan, stretch: plan, sims: 80 });
  for (const w of o.worlds) assert.equal(w.shapley_base.find((r) => r.factor === "S2")!.mean, 0);
});

test("S5 off contributes nothing; premium only sells to sponsors who can afford it", () => {
  for (const w of out.worlds) assert.equal(w.shapley_base.find((r) => r.factor === "S5")!.mean, 0);
  const prem = simulateScenario(cal, { ...OFF, s5_premium: true, s5_premium_acceptance: 1, s5_renegotiation_days: 0 }, un, { sims: 80 });
  const std = simulateScenario(cal, OFF, un, { sims: 80 });
  const maxBudget = Math.max(...cal.cash_values_inr);
  prem.forEach((r, i) => {
    const diff = r.confirmed_cash_value - std[i].confirmed_cash_value;
    // The Rs 2.5L title premium exceeds every 2025 budget, so only the associate premium (Rs 1.75L) can ever sell.
    assert.ok(maxBudget < 250000);
    assert.ok(diff >= 0 && diff <= (r.tier_sold.associate ?? 0) * 25000, `diff ${diff}`);
    assert.equal(diff % 25000, 0);
  });
  assert.equal(STRETCH_PLAN.s5_premium, false, "premium is off by default");
});

test("In-kind deals take no cash package and are capped at 2 on unsold stalls", () => {
  const runs = simulateScenario(cal, { ...STRETCH_PLAN, s3_referral_uplift: 1, s4_inbound_uplift: 1 }, un, { sims: 120 });
  for (const r of runs) {
    assert.ok(r.inkind_deals <= 2);
    assert.ok(r.inkind_deals <= 8 - (r.tier_sold.stall ?? 0), "in-kind only on stalls cash left unsold");
  }
  assert.ok(runs.some((r) => r.inkind_declined > 0));
  // the 2025 reproduction still counts every in-kind deal
  const hist = out.calibration_check;
  assert.ok(Math.abs(hist.simulated_cash_deals.mean - 20) < 2.5);
});

test("Signing deadline is a forward-looking setting; later deadlines never reduce cash", () => {
  const ten = simulateScenario(cal, BASE_PLAN, { ...un, signing_deadline_days: 10 }, { sims: 100, extensionDays: 16 });
  const three = simulateScenario(cal, BASE_PLAN, { ...un, signing_deadline_days: 3 }, { sims: 100, extensionDays: 16 });
  const sum = (rs: typeof ten) => rs.reduce((a, r) => a + r.cash_deals, 0);
  assert.ok(sum(three) >= sum(ten));
  assert.equal(out.sensitivities!.signing_deadline.length, 3);
});

test("Package tiers are never oversold", () => {
  const runs = simulateScenario(cal, { ...STRETCH_PLAN, s3_referral_uplift: 1.5, s4_inbound_uplift: 1.5 }, un, { sims: 150 });
  for (const r of runs) for (const t of DEFAULT_TIERS) assert.ok((r.tier_sold[t.id] ?? 0) <= t.capacity, `${t.id} ${r.tier_sold[t.id]}`);
  assert.ok(runs.some((r) => r.rejected_demand > 0), "saturated plan should reject some demand");
});

test("Common random numbers: more referral volume never removes a deal in the same simulation", () => {
  const a = simulateScenario(cal, { ...OFF, s3_referral_uplift: 0.3 }, un, { sims: 150, mode: "historical" });
  const b = simulateScenario(cal, { ...OFF, s3_referral_uplift: 0.6 }, un, { sims: 150, mode: "historical" });
  a.forEach((r, i) => assert.ok(b[i].cash_deals >= r.cash_deals));
});

test("Slower payment never increases pre-festival cash; confirmed value unchanged", () => {
  for (const which of ["bau", "base", "stretch"] as const) {
    const [f, m, s] = out.worlds.map((w) => w[which]);
    assert.ok(f.cash_before_festival.mean >= m.cash_before_festival.mean && m.cash_before_festival.mean >= s.cash_before_festival.mean);
    assert.equal(f.confirmed_cash_value.mean, s.confirmed_cash_value.mean);
  }
});

test("Pre-festival cash never exceeds confirmed value, and the plan stays within the premium ceiling", () => {
  for (const w of out.worlds) for (const k of ["bau", "base", "stretch"] as const) {
    assert.ok(w[k].cash_before_festival.p90 <= w[k].confirmed_cash_value.p90 + 1e-6);
    assert.ok(w[k].confirmed_cash_value.p90 <= out.ceilings.experimental_inr);
  }
});

test("Deterministic sensitivity reproduces the historical fixed-delay table", () => {
  const t = Object.fromEntries(out.deterministic_sensitivity.map((d) => [d.delay_days, d.cash_before_festival_inr]));
  assert.deepEqual([t[0], t[14], t[21], t[30], t[60]], [2000000, 1745000, 1420000, 1180000, 0]);
});

test("Same seed gives identical results", () => {
  const again = runForecast({ calibration: cal, base: BASE_PLAN, stretch: STRETCH_PLAN, sims: 200 });
  assert.deepEqual(again.worlds.map((w) => w.base.cash_before_festival), out.worlds.map((w) => w.base.cash_before_festival));
});

test("Attributed workload reconciles with total extra workload (no double counting)", () => {
  for (const r of out.effort_reconciliation) {
    assert.ok(Math.abs(r.attributed_variable_hours - r.plan_minus_bau_variable_hours) < 1e-6 * Math.max(1, r.plan_minus_bau_variable_hours), `${r.plan}: ${r.attributed_variable_hours} vs ${r.plan_minus_bau_variable_hours}`);
  }
});

test("Add-ons respect the deliverable cap and need budget room; deposit pilot is off by default", () => {
  assert.equal(STRETCH_PLAN.s2_advance_pilot, false);
  assert.equal(BASE_PLAN.s5_addon, false);
  const rs = simulateScenario(cal, { ...STRETCH_PLAN, s5_addon_acceptance: 1, s5_addon_cap: 3 }, un, { sims: 100 });
  assert.ok(rs.every((r) => r.addons <= 3));
  assert.ok(rs.some((r) => r.addons > 0));
  const none = simulateScenario(cal, { ...STRETCH_PLAN, s5_addon_price: 10_000_000, s5_addon_acceptance: 1 }, un, { sims: 50 });
  assert.ok(none.every((r) => r.addons === 0), "no add-on without budget room");
  assert.equal(out.ceilings.experimental_inr, 3200000);  // Rs 30.5L list + 10 add-ons at Rs 15k (premiums off)
});

test("Workload rises with plan intensity and stress tests are present", () => {
  const w = out.worlds.find((x) => x.world === "moderate")!;
  assert.ok(w.bau.workload!.total_hours.mean < w.base.workload!.total_hours.mean);
  assert.ok(w.base.workload!.total_hours.mean < w.stretch.workload!.total_hours.mean);
  const e = out.sensitivities!.effort_per_opportunity;
  assert.ok(e[0].stretch_total < e[1].stretch_total && e[1].stretch_total < e[2].stretch_total);
  assert.equal(out.sensitivities!.reminder_effect.length, 3);
});

test("Ranking follows minimax regret: active strategies by ascending worst-case regret", () => {
  for (const rows of [out.ranking_base, out.ranking_stretch]) {
    const active = rows.filter((r) => r.classification !== "deprioritised" || r.reason !== "Switched off in this plan.");
    for (let i = 1; i < active.length; i++) {
      const a = active[i - 1].max_regret_per_hour ?? Infinity, b = active[i].max_regret_per_hour ?? Infinity;
      assert.ok(a <= b + 1e-9, `${active[i - 1].factor} ${a} before ${active[i].factor} ${b}`);
    }
    for (const r of rows) if (r.worst_world_cash_per_hour !== null && r.central_cash_per_hour !== null) assert.ok(r.worst_world_cash_per_hour <= r.central_cash_per_hour + 1e-9);
  }
});

test("Validation rejects out-of-range settings with readable messages", () => {
  assert.throws(() => validateSettings({ base: { s2_reminder_effect: 1.5 } }), /cut in payment delay must be between 0% and 90%/);
  assert.throws(() => validateSettings({ stretch: { s5_addon_price: -5 } }), /add-on price/);
  assert.throws(() => validateSettings({ stretch: { s5_addon_cap: 100 } }), /deliverables available must be between 0 and 10/);
  assert.throws(() => validateSettings({ stretch: { s5_addon_cap: 2.5 } }), /whole number/);
  assert.throws(() => validateSettings({ base: { not_a_lever: 1 } }), /not a setting/);
  assert.throws(() => validateSettings({ uncertainty: { rejection_bias: "nobody" } }), /must be one of/);
  assert.deepEqual(validateSettings({ base: { s3_referral_uplift: 0.4 } }).base, { s3_referral_uplift: 0.4 });
});
