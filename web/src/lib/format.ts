const inr = new Intl.NumberFormat("en-IN", { maximumFractionDigits: 0 });

/** ₹ with Indian digit grouping; large values as lakh (L). */
export function rupees(v: number | null | undefined, opts: { compact?: boolean } = {}): string {
  if (v === null || v === undefined) return "—";
  if (opts.compact && Math.abs(v) >= 100000) {
    const l = v / 100000;
    return `₹${l.toFixed(l >= 10 ? 1 : 2).replace(/\.0+$|(\.\d*[1-9])0+$/, "$1")}L`;
  }
  return `₹${inr.format(v)}`;
}

export function num(v: number | null | undefined): string {
  return v === null || v === undefined ? "—" : inr.format(v);
}

export function pct(v: number | null | undefined, digits = 0): string {
  return v === null || v === undefined ? "—" : `${(v * 100).toFixed(digits)}%`;
}

const dfmt = new Intl.DateTimeFormat("en-IN", { day: "numeric", month: "short", year: "numeric", timeZone: "Asia/Kolkata" });
const dshort = new Intl.DateTimeFormat("en-IN", { day: "numeric", month: "short", timeZone: "Asia/Kolkata" });

export function day(v: string | Date | null | undefined, short = false): string {
  if (!v) return "—";
  const d = typeof v === "string" ? new Date(v.length === 10 ? `${v}T12:00:00+05:30` : v) : v;
  return (short ? dshort : dfmt).format(d);
}

export function stageLabel(s: string): string {
  return ({
    prospecting: "Prospecting", contacted: "Contacted", proposal_sent: "Proposal sent", negotiating: "Negotiating",
    partner_confirmed: "Confirmed", lost: "Lost", withdrawn: "Withdrawn",
  } as Record<string, string>)[s] ?? s;
}

export const STAGES = ["prospecting", "contacted", "proposal_sent", "negotiating", "partner_confirmed", "lost", "withdrawn"];

export function addDays(iso: string, n: number): string {
  const d = new Date(`${iso}T12:00:00Z`);
  d.setUTCDate(d.getUTCDate() + n);
  return d.toISOString().slice(0, 10);
}
