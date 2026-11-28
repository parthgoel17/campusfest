import "server-only";
import { defaultAsOf } from "./db";

export type SearchParams = Promise<Record<string, string | string[] | undefined>>;

/** The snapshot date for a page: ?asOf=YYYY-MM-DD, else the last covered date in the source data. */
export async function resolveAsOf(searchParams: SearchParams): Promise<string> {
  const sp = await searchParams;
  const v = typeof sp.asOf === "string" ? sp.asOf : undefined;
  if (v && /^\d{4}-\d{2}-\d{2}$/.test(v) && !Number.isNaN(Date.parse(v))) return v;
  return defaultAsOf();
}

export function first(sp: Record<string, string | string[] | undefined>, k: string): string | undefined {
  const v = sp[k];
  return Array.isArray(v) ? v[0] : v;
}
