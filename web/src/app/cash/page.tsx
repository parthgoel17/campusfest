import { readFn, sql } from "@/lib/db";
import { resolveAsOf, type SearchParams } from "@/lib/asof";
import { day, rupees } from "@/lib/format";
import type { CashSummary } from "@/lib/types";
import { PageHeader, Stat } from "@/components/bits";
import { AskLink } from "@/components/AskLink";
import { InvoiceDialog, PaymentDialog, PromiseDialog, VoidInvoiceButton } from "@/components/forms";

type Inv = { invoice_id: number; opportunity_id: string; opportunity_name: string; amount_inr: number; issued_at: string; due_at: string; terms: string | null; source: string; status: string; paid: number; payments: number; promised: string | null };

const short = (n: string) => n.replace(" festival partnership", "");
const dd = (v: number | null) => (v === null || v === undefined ? "—" : `${Math.round(Number(v))} days`);

export default async function Cash({ searchParams }: { searchParams: SearchParams }) {
  const asOf = await resolveAsOf(searchParams);
  const cash = await readFn<CashSummary>("cash_summary", asOf);
  const invoices = (await sql`
    SELECT i.invoice_id, i.opportunity_id, o.opportunity_name, i.amount_inr, i.issued_at, i.due_at, i.terms, i.source, i.status,
           to_char(i.promised_pay_date, 'YYYY-MM-DD') AS promised,
           coalesce((SELECT sum(amount_inr) FROM payments p WHERE p.invoice_id=i.invoice_id AND p.received_at < cf_cutoff(${asOf}::date)),0) AS paid,
           (SELECT count(*) FROM payments p WHERE p.invoice_id=i.invoice_id) AS payments
    FROM invoices i JOIN opportunities o USING(opportunity_id)
    WHERE i.issued_at < cf_cutoff(${asOf}::date) ORDER BY i.issued_at`) as unknown as Inv[];
  const anySim = cash.collected_before_festival_simulated_inr > 0;

  return (
    <>
      <PageHeader title="Cash"
        intro="The goal is cash received before the festival opens on 12 April. A confirmed deal is a promise; only payments dated before the festival count." />

      <section className="panel mb-5 px-5 py-4" aria-labelledby="flow-h">
        <h2 id="flow-h" className="sr-only">From confirmed to collected</h2>
        <div className="flex flex-wrap items-end gap-x-8 gap-y-3">
          {[
            { v: cash.confirmed_cash_value_inr, l: `confirmed, ${cash.confirmed_cash_deals} deals` },
            { v: cash.invoiced_inr, l: "invoiced" },
            { v: cash.collected_before_festival_recorded_inr, l: "collected before the festival", strong: true },
          ].map((x, i) => (
            <div key={x.l} className="flex items-end gap-8">
              {i > 0 && <span aria-hidden className="pb-6 text-muted">→</span>}
              <div><div className={`text-3xl font-bold ${x.strong && x.v > 0 ? "text-teal" : ""}`}>{rupees(x.v, { compact: true })}</div><div className="text-sm text-muted">{x.l}</div></div>
            </div>
          ))}
          <dl className="ml-auto grid grid-cols-[auto_auto] gap-x-4 gap-y-0.5 text-sm">
            <dt className="text-muted">Outstanding</dt><dd className="text-right">{rupees(cash.outstanding_inr, { compact: true })}</dd>
            <dt className="text-muted">Overdue</dt><dd className={`text-right ${cash.overdue_inr > 0 ? "font-semibold text-brick" : ""}`}>{rupees(cash.overdue_inr, { compact: true })}</dd>
            <dt className="text-muted">Arrived after the festival</dt><dd className="text-right">{rupees(cash.collected_after_festival_inr, { compact: true })}</dd>
          </dl>
        </div>
        <details className="mt-3 text-sm text-muted">
          <summary className="cursor-pointer">Why collected starts at zero, and what the figures mean</summary>
          <p className="mt-1">
            The 2025 records hold confirmed deals but no payments, so nothing counts as collected until payments are recorded here.
            Recorded payments are kept apart from simulated demo payments ({anySim ? rupees(cash.collected_before_festival_simulated_inr, { compact: true }) : "none"} so far), and neither is ever added to confirmed value.
            The forecast for next year is on Forecast and bets.
          </p>
        </details>
      </section>

      {cash.deals_without_invoice > 0 && (
        <div className="mb-5 flex flex-wrap items-center gap-x-4 gap-y-2 rounded-lg border border-brick/30 bg-brick-soft/60 px-4 py-3">
          <p className="flex-1"><b>{cash.deals_without_invoice} confirmed {cash.deals_without_invoice === 1 ? "deal has" : "deals have"} no invoice ({rupees(cash.uninvoiced_confirmed_inr, { compact: true })}).</b> Nothing can be paid before the festival until it is invoiced.</p>
          <a href="#deals-h" className="btn py-1">Invoice them below</a>
          <AskLink q="Which confirmed deals still need an invoice, and which should we invoice first for cash before the festival? Create tasks." />
        </div>
      )}

      {cash.collection_timing.invoices === 0 ? (
        <p className="mb-5 text-sm text-muted">Payment speed (days to invoice, days to pay, missed promises) appears here once invoices exist.</p>
      ) : (
      <section aria-labelledby="speed-h" className="mb-5">
        <h2 id="speed-h" className="mb-2">How fast sponsors pay</h2>
        <div className="grid grid-cols-2 gap-3 lg:grid-cols-5">
          <Stat label="Days, signing to invoice" value={dd(cash.collection_timing.median_confirm_to_invoice_days)} sub="Median; target within 1 business day" />
          {(() => {
            const t = cash.collection_timing, sh = t.share_paid_within_27d;
            return <Stat label="Paid within 27 days" value={t.mature_invoices_27d ? `${Math.round(Number(sh) * 100)}%` : "—"}
              sub={t.mature_invoices_27d ? `${t.paid_within_27d} of ${t.mature_invoices_27d} invoices at least 27 days old` : "No invoice is 27 days old yet"}
              tone={t.mature_invoices_27d >= 10 && sh !== null ? (Number(sh) >= 0.5 ? "good" : Number(sh) < 0.3 ? "bad" : undefined) : undefined} />;
          })()}
          <Stat label="Days to pay, paid invoices" value={dd(cash.collection_timing.median_invoice_to_payment_days_paid_only)}
            sub={`${cash.collection_timing.paid_in_full} paid in full; flatters speed on its own`} />
          <Stat label="Oldest unpaid invoice" value={dd(cash.collection_timing.oldest_open_invoice_age_days)} sub={`${cash.collection_timing.open} open invoices`} />
          <Stat label="Promised pay dates" value={cash.collection_timing.invoices ? `${cash.collection_timing.with_promised_pay_date} of ${cash.collection_timing.invoices}` : "None"}
            sub={`${cash.collection_timing.missed_promises} missed so far`} tone={cash.collection_timing.missed_promises > 0 ? "bad" : undefined} />
        </div>
        <p className="mt-2 text-sm text-muted">
          The base plan assumes follow-up cuts the median payment delay to 27 days, so half of invoices should be paid within 27 days. Judge once 10 invoices are at least 27 days old: 50% or more paid, keep the process; 30–50%, verify commitments and escalate late invoices; under 30%, rerun the forecast with no speed-up.
        </p>
      </section>
      )}

      {cash.receipts_on_unconfirmed_deals.length > 0 && (
        <div role="status" className="mb-5 rounded-[10px] border border-brick/40 bg-brick-soft px-4 py-3 text-sm">
          <span className="font-semibold text-brick">Receipts held on deals that are no longer confirmed: </span>
          {cash.receipts_on_unconfirmed_deals.map((r) => `${short(r.opportunity_name)} (${r.stage}, ${rupees(r.received_inr)})`).join("; ")}.
          The receipts are kept; agree a refund or replacement deliverable with the sponsor.
        </div>
      )}

      <div className="grid gap-5">
        <section className="panel overflow-x-auto" aria-labelledby="deals-h">
          <h2 id="deals-h" className="px-5 pt-4">Confirmed cash deals</h2>
          <table className="data mt-2">
            <thead><tr><th>Deal</th><th>Confirmed</th><th className="num">Value</th><th className="num">Invoiced</th><th className="num">Before festival</th><th className="num">Total received</th><th></th></tr></thead>
            <tbody>
              {cash.deals.map((d) => (
                <tr key={d.opportunity_id}>
                  <td><div className="font-medium">{short(d.opportunity_name)}</div><div className="text-xs text-muted">{d.opportunity_id}</div></td>
                  <td>{day(d.confirmed_at, true)}</td>
                  <td className="num">{rupees(d.confirmed_value_inr)}</td>
                  <td className="num">{d.invoiced_inr ? rupees(d.invoiced_inr) : <span className="text-brick">None</span>}</td>
                  <td className="num">{d.collected_before_festival_inr ? rupees(d.collected_before_festival_inr) : "—"}</td>
                  <td className="num">{d.collected_total_inr ? rupees(d.collected_total_inr) : "—"}</td>
                  <td>{d.invoiced_inr < d.confirmed_value_inr && <InvoiceDialog deal={d} asOf={asOf} />}</td>
                </tr>
              ))}
              {cash.deals.length === 0 && <tr><td colSpan={7} className="py-6 text-center text-muted">No confirmed cash deals at this date.</td></tr>}
            </tbody>
          </table>
        </section>

        <section className="panel overflow-x-auto" aria-labelledby="inv-h">
          <h2 id="inv-h" className="px-5 pt-4">Invoices</h2>
          <table className="data mt-2">
            <thead><tr><th>Invoice</th><th>Issued</th><th>Due</th><th>Promised</th><th className="num">Amount</th><th className="num">Paid</th><th></th></tr></thead>
            <tbody>
              {invoices.map((i) => {
                const overdue = i.status !== "void" && i.paid < i.amount_inr && new Date(i.due_at) < new Date(`${asOf}T23:59:59+05:30`);
                return (
                  <tr key={i.invoice_id} className={i.status === "void" ? "text-muted" : ""}>
                    <td>
                      <div className="font-medium">#{i.invoice_id} {short(i.opportunity_name)}</div>
                      <div className="text-xs text-muted">{i.status === "void" ? "Void. " : ""}{i.terms ?? "No terms noted"}{i.source === "simulated" ? ", simulated" : ""}</div>
                    </td>
                    <td>{day(i.issued_at, true)}</td>
                    <td className={overdue ? "font-semibold text-brick" : ""}>{day(i.due_at, true)}</td>
                    <td>{i.promised ? day(i.promised, true) : <span className="text-muted">None</span>}</td>
                    <td className="num">{rupees(i.amount_inr)}</td>
                    <td className="num">{rupees(i.paid)}</td>
                    <td className="whitespace-nowrap">
                      {i.status !== "void" && i.paid < i.amount_inr && (
                        <div className="flex gap-1">
                          <PaymentDialog inv={{ invoice_id: i.invoice_id, outstanding: i.amount_inr - i.paid, label: `invoice #${i.invoice_id}` }} asOf={asOf} />
                          <PromiseDialog inv={{ invoice_id: i.invoice_id, label: `invoice #${i.invoice_id}`, promised: i.promised }} />
                          {i.payments === 0 && <VoidInvoiceButton id={i.invoice_id} />}
                        </div>
                      )}
                    </td>
                  </tr>
                );
              })}
              {invoices.length === 0 && <tr><td colSpan={7} className="py-6 text-center text-muted">No invoices yet. Invoice a confirmed deal to start tracking collection.</td></tr>}
            </tbody>
          </table>
        </section>
      </div>
    </>
  );
}
