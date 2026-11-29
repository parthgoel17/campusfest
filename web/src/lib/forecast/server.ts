import "server-only";
import { createHash } from "node:crypto";
import { readFn, writeFn } from "@/lib/db";
import type { Resources } from "@/lib/types";
import {
  BASE_PLAN, STRETCH_PLAN, DEFAULT_UNCERTAINTY, DEFAULT_EFFORT, runForecast,
  type Calibration, type Effort, type ForecastOutput, type Levers, type Tier, type Uncertainty,
} from "./engine";
import { validateSettings, type ForecastSettings } from "./validate";

/** One simulation count and seed for the Plan page and the copilot, so both report identical numbers. */
export const SIMS = 300;
export const SEED = 20250412;
export const PRODUCTIVE_WEEKS = { bau: 12, plan: 14 } as const;

export type ResolvedParams = {
  base: Levers; stretch: Levers; uncertainty: Omit<Uncertainty, "median_delay_days">; effort: Effort; include_app_edits: boolean;
};
export type Full = ForecastOutput & {
  params: ResolvedParams;
  /** Where the settings came from: the saved Plan settings, or the defaults when none are saved. */
  settings: { source: "saved" | "defaults"; saved_at: string | null; saved_by: string | null; overrides: ForecastSettings | null };
};
type Saved = { params: ForecastSettings; updated_at: string; updated_by: string | null } | null;

const cache = new Map<string, Full>();

function merge(a: ForecastSettings, b: ForecastSettings | undefined): ForecastSettings {
  if (!b) return a;
  return {
    base: { ...a.base, ...b.base }, stretch: { ...a.stretch, ...b.stretch },
    uncertainty: { ...a.uncertainty, ...b.uncertainty }, effort: { ...a.effort, ...b.effort },
    include_app_edits: b.include_app_edits ?? a.include_app_edits,
  };
}

export async function getSavedSettings(): Promise<Saved> {
  return readFn<Saved>("plan_settings_get");
}

/**
 * The single forecast used by the Plan page and the copilot.
 * Starts from the saved Plan settings (or the defaults), applies any what-if overrides on top, validates,
 * and runs the engine with live calibration, packages and team capacity.
 */
export async function getForecast(opts: { overrides?: unknown; useSaved?: boolean } = {}): Promise<Full> {
  const overrides = opts.overrides === undefined ? undefined : validateSettings(opts.overrides);
  const saved = opts.useSaved === false ? null : await getSavedSettings();
  const settings = validateSettings(merge(saved?.params ?? {}, overrides));
  const includeApp = settings.include_app_edits ?? false;

  const [cal, res, pk] = await Promise.all([
    readFn<Calibration>("forecast_calibration", includeApp),
    readFn<Resources>("resource_summary"),
    readFn<{ tier_id: string; label: string; capacity: number; price_inr: number; premium_price_inr: number | null }[]>("packages_list"),
  ]);
  const tiers: Tier[] = pk.map((t) => ({ id: t.tier_id, label: t.label, capacity: Number(t.capacity), price_inr: Number(t.price_inr),
    ...(t.premium_price_inr ? { premium_price_inr: Number(t.premium_price_inr) } : {}) }));
  const base = { ...BASE_PLAN, ...settings.base };
  const stretch = { ...STRETCH_PLAN, ...settings.stretch };
  const uncertainty = { ...DEFAULT_UNCERTAINTY, ...settings.uncertainty };
  // Team capacity comes from the Budget & team page; workload assumptions are the approved defaults unless changed.
  const effort: Effort = { ...DEFAULT_EFFORT, ...settings.effort, programme: DEFAULT_EFFORT.programme,
    productive_weeks_plan: PRODUCTIVE_WEEKS.plan, team_capacity_per_week: Number(res.hours_available_per_week) || DEFAULT_EFFORT.team_capacity_per_week };

  const meta: Full["settings"] = { source: saved ? "saved" : "defaults", saved_at: saved?.updated_at ?? null, saved_by: saved?.updated_by ?? null,
    overrides: overrides ?? null };
  const key = createHash("sha1").update(JSON.stringify({ cal, tiers, base, stretch, uncertainty, effort })).digest("hex");
  const hit = cache.get(key);
  if (hit) return { ...hit, settings: meta };
  const out = runForecast({ calibration: cal, tiers, base, stretch, uncertainty, sims: SIMS, seed: SEED, effort });
  const full: Full = { ...out, params: { base, stretch, uncertainty, effort, include_app_edits: includeApp }, settings: meta };
  if (cache.size > 30) cache.delete(cache.keys().next().value as string);
  cache.set(key, full);
  return full;
}

/** Validate and save the Plan page's settings (null clears them, restoring defaults). */
export async function saveSettings(settings: unknown, actor = "user") {
  if (settings === null) return writeFn("app_save_plan_settings", { params: null, actor });
  const v = validateSettings(settings);
  return writeFn("app_save_plan_settings", { params: v, actor });
}
