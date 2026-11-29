import "server-only";
import { createHash } from "node:crypto";
import { readFn } from "@/lib/db";
import type { Resources } from "@/lib/types";
import {
  BASE_PLAN, STRETCH_PLAN, DEFAULT_UNCERTAINTY, DEFAULT_EFFORT, runForecast,
  type Calibration, type Effort, type ForecastOutput, type Levers, type Uncertainty,
} from "./engine";

export type ForecastParams = {
  base?: Partial<Levers>; stretch?: Partial<Levers>;
  uncertainty?: Partial<Omit<Uncertainty, "median_delay_days">>;
  effort?: Partial<Omit<Effort, "team_capacity_per_week" | "programme">>;
  sims?: number;
};

export const PRODUCTIVE_WEEKS = { bau: 12, plan: 14 } as const;
type Full = ForecastOutput & { params: { base: Levers; stretch: Levers; uncertainty: Omit<Uncertainty, "median_delay_days">; effort: Effort } };
const cache = new Map<string, Full>();

/** One forecast for the app and the copilot. Calibration and team capacity are read live, so data edits flow through. */
export async function getForecast(params: ForecastParams = {}) {
  const [cal, res] = await Promise.all([readFn<Calibration>("forecast_calibration"), readFn<Resources>("resource_summary")]);
  const base = { ...BASE_PLAN, ...params.base };
  const stretch = { ...STRETCH_PLAN, ...params.stretch };
  const uncertainty = { ...DEFAULT_UNCERTAINTY, ...params.uncertainty };
  const sims = Math.min(Math.max(params.sims ?? 300, 50), 600);
  // Team capacity comes from the Budget & team page; workload assumptions are the approved defaults unless overridden.
  const clampH = (v: unknown, d: number) => (typeof v === "number" && Number.isFinite(v) ? Math.min(Math.max(v, 0), 40) : d);
  const effort: Effort = { ...DEFAULT_EFFORT,
    hours_per_prospect: clampH(params.effort?.hours_per_prospect, DEFAULT_EFFORT.hours_per_prospect),
    hours_per_worked_opportunity: clampH(params.effort?.hours_per_worked_opportunity, DEFAULT_EFFORT.hours_per_worked_opportunity),
    hours_per_cash_deal_collection: clampH(params.effort?.hours_per_cash_deal_collection, DEFAULT_EFFORT.hours_per_cash_deal_collection),
    programme: DEFAULT_EFFORT.programme,
    productive_weeks_plan: PRODUCTIVE_WEEKS.plan, team_capacity_per_week: Number(res.hours_available_per_week) || DEFAULT_EFFORT.team_capacity_per_week };

  const key = createHash("sha1").update(JSON.stringify({ cal, base, stretch, uncertainty, sims, effort })).digest("hex");
  const hit = cache.get(key);
  if (hit) return hit;
  const out = runForecast({ calibration: cal, base, stretch, uncertainty, sims, effort });
  const full: Full = { ...out, params: { base, stretch, uncertainty, effort } };
  if (cache.size > 30) cache.delete(cache.keys().next().value as string);
  cache.set(key, full);
  return full;
}
