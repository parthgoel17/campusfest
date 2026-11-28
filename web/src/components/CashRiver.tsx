import { num, pct, rupees } from "@/lib/format";
import type { CashSummary, Kpis } from "@/lib/types";

/**
 * The signature view: one continuous band from brands contacted to cash collected.
 * Count stages are ink; money stages are marigold; the collected stage is hatched when the
 * data has no receipts, so the measurement gap is visible rather than hidden.
 */
export function CashRiver({ k, cash }: { k: Kpis; cash: CashSummary }) {
  const counts = [
    { label: "Brands contacted", n: k.brands_contacted },
    { label: "Qualified brands", n: k.qualified_brands },
    { label: "Opportunities", n: k.opportunities_created },
    { label: "Reached proposal", n: k.opportunities_reached_proposal },
    { label: "Confirmed deals", n: k.confirmed_partnerships },
  ];
  const max = Math.max(1, ...counts.map((c) => c.n));
  const money = [
    { label: "Confirmed cash", v: k.confirmed_cash_value_inr, sub: `${k.confirmed_cash_partnerships} cash deals` },
    { label: "Invoiced", v: cash.invoiced_inr, sub: cash.invoiced_inr ? `${rupees(cash.uninvoiced_confirmed_inr, { compact: true })} not yet invoiced` : "No invoices recorded" },
    { label: "Collected before festival", v: cash.any_payment_records ? cash.collected_before_festival_inr : null,
      sub: cash.any_payment_records
        ? `${rupees(cash.collected_before_festival_recorded_inr, { compact: true })} recorded, ${rupees(cash.collected_before_festival_simulated_inr, { compact: true })} simulated`
        : "Not in the source data" },
  ];
  const moneyMax = Math.max(1, k.confirmed_cash_value_inr);

  return (
    <section className="panel p-5" aria-labelledby="river-h">
      <div className="mb-4 flex flex-wrap items-baseline justify-between gap-2">
        <h2 id="river-h">From first contact to cash in the bank</h2>
        <p className="text-sm text-muted">Bar height is relative within each part of the band: counts on the left, rupees on the right.</p>
      </div>
      <div className="grid grid-cols-2 gap-x-2 gap-y-5 sm:grid-cols-4 lg:grid-cols-8">
        {counts.map((c, i) => {
          const prev = i > 0 ? counts[i - 1].n : null;
          return (
            <div key={c.label} className="flex flex-col">
              <div className="flex h-28 items-end">
                <div className="w-full rounded-t-[4px] bg-ink-2" style={{ height: `${Math.max(4, (c.n / max) * 100)}%`, opacity: 0.55 + 0.45 * (i / counts.length) }} />
              </div>
              <div className="nums mt-2 text-xl font-bold">{num(c.n)}</div>
              <div className="text-sm leading-tight">{c.label}</div>
              <div className="text-xs text-muted">{prev ? `${pct(c.n / prev)} of previous` : " "}</div>
            </div>
          );
        })}
        {money.map((m, i) => (
          <div key={m.label} className={`flex flex-col ${i === 0 ? "lg:border-l lg:border-dashed lg:border-line lg:pl-2" : ""}`}>
            <div className="flex h-28 items-end">
              {m.v === null ? (
                <div className="hatch h-full w-full rounded-t-[4px] border border-dashed border-ink-2/40" aria-hidden />
              ) : (
                <div className="w-full rounded-t-[4px] bg-marigold" style={{ height: `${Math.max(m.v ? 4 : 1, (m.v / moneyMax) * 100)}%`, opacity: 1 - i * 0.15 }} />
              )}
            </div>
            <div className={`nums mt-2 text-xl font-bold ${m.v === null ? "text-muted" : ""}`}>{m.v === null ? "Unknown" : rupees(m.v, { compact: true })}</div>
            <div className="text-sm leading-tight">{m.label}</div>
            <div className="text-xs text-muted">{m.sub}</div>
          </div>
        ))}
      </div>
    </section>
  );
}
