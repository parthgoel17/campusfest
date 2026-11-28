import { readFn, sql } from "@/lib/db";
import { resolveAsOf, type SearchParams } from "@/lib/asof";
import { day, rupees } from "@/lib/format";
import type { CashSummary } from "@/lib/types";
import { PageHeader, Stat } from "@/components/bits";
import { InvoiceDialog, PaymentDialog } from "@/components/forms";

type Inv = { invoice_id: number; opportunity_id: string; opportunity_name: string; amount_inr: number; issued_at: string; due_at: string; terms: string | null; source: string; paid: number };

export default async function Cash({ searchParams }: { searchParams: SearchParams }) {
  const asOf = await resolveAsOf(searchParams);
  const cash = await readFn<CashSummary>("cash_summary", asOf);
  const invoices = (await sql`
    SELECT i.invoice_id, i.opportunity_id, o.opportunity_name, i.amount_inr::int AS amount_inr, i.issued_at, i.due_at, i.terms, i.source,
           coalesce((SELECT sum(amount_inr) FROM payments p WHERE p.invoice_id=i.invoice_id AND p.received_at < cf_cutoff(${asOf}::date)),0)::int AS paid
    FROM invoices i JOIN opportunities o USING(opportunity_id)
    WHERE i.issued_at < cf_cutoff(${asOf}::date) AND i.status <> 'void' ORDER BY i.issued_at`) as unknown as Inv[];

  return (
    <>
      <PageHeader title="Cash" intro="Our objective is cash received before the festival. Confirmed value is a promise; only recorded payments count as collected." />
      {!cash.any_payment_records && (
        <div className="mb-5 rounded-[10px] border border-dashed border-ink-2/40 bg-white px-4 py-3 text-sm">
          <span className="font-semibold">The source data has no invoices or bank receipts.</span>{" "}
          Historical cash collected is unknown. Invoices and payments you record here are labelled as entered in the app and count from their dates onward.
        </div>
      )}
      <div className="mb-5 grid grid-cols-2 gap-3 lg:grid-cols-5">
        <Stat label="Confirmed cash" value={rupees(cash.confirmed_cash_value_inr, { compact: true })} sub={`${cash.confirmed_cash_deals} deals`} tone="money" />
        <Stat label="Not yet invoiced" value={rupees(cash.uninvoiced_confirmed_inr, { compact: true })} sub={`${cash.deals_without_invoice} deals with no invoice`} tone={cash.uninvoiced_confirmed_inr > 0 ? "bad" : undefined} />
        <Stat label="Invoiced" value={rupees(cash.invoiced_inr, { compact: true })} />
        <Stat label="Collected" value={cash.any_payment_records ? rupees(cash.collected_inr, { compact: true }) : "Unknown"} sub={cash.any_payment_records ? "Recorded payments" : "No receipts recorded"} tone={cash.any_payment_records ? "good" : undefined} />
        <Stat label="Overdue" value={rupees(cash.overdue_inr, { compact: true })} tone={cash.overdue_inr > 0 ? "bad" : undefined} />
      </div>

      <div className="grid gap-5 xl:grid-cols-2">
        <section className="panel overflow-x-auto" aria-labelledby="deals-h">
          <h2 id="deals-h" className="px-5 pt-4">Confirmed cash deals</h2>
          <table className="data mt-2">
            <thead><tr><th>Deal</th><th>Confirmed on</th><th className="num">Value</th><th className="num">Invoiced</th><th className="num">Collected</th><th></th></tr></thead>
            <tbody>
              {cash.deals.map((d) => (
                <tr key={d.opportunity_id}>
                  <td><div className="font-medium">{d.opportunity_name.replace(" festival partnership", "")}</div><div className="text-xs text-muted">{d.opportunity_id}</div></td>
                  <td>{day(d.confirmed_at, true)}</td>
                  <td className="num">{rupees(d.confirmed_value_inr)}</td>
                  <td className="num">{d.invoiced_inr ? rupees(d.invoiced_inr) : <span className="text-brick">None</span>}</td>
                  <td className="num">{d.collected_inr ? rupees(d.collected_inr) : "—"}</td>
                  <td>{d.invoiced_inr < d.confirmed_value_inr && <InvoiceDialog deal={d} asOf={asOf} />}</td>
                </tr>
              ))}
              {cash.deals.length === 0 && <tr><td colSpan={6} className="py-6 text-center text-muted">No confirmed cash deals at this date.</td></tr>}
            </tbody>
          </table>
        </section>

        <section className="panel overflow-x-auto" aria-labelledby="inv-h">
          <h2 id="inv-h" className="px-5 pt-4">Invoices</h2>
          <table className="data mt-2">
            <thead><tr><th>Invoice</th><th>Issued</th><th>Due</th><th className="num">Amount</th><th className="num">Paid</th><th></th></tr></thead>
            <tbody>
              {invoices.map((i) => {
                const overdue = i.paid < i.amount_inr && new Date(i.due_at) < new Date(`${asOf}T23:59:59+05:30`);
                return (
                  <tr key={i.invoice_id}>
                    <td><div className="font-medium">#{i.invoice_id} {i.opportunity_name.replace(" festival partnership", "")}</div><div className="text-xs text-muted">{i.terms ?? "No terms noted"}{i.source === "simulated" ? ", simulated" : ""}</div></td>
                    <td>{day(i.issued_at, true)}</td>
                    <td className={overdue ? "font-semibold text-brick" : ""}>{day(i.due_at, true)}</td>
                    <td className="num">{rupees(i.amount_inr)}</td>
                    <td className="num">{rupees(i.paid)}</td>
                    <td>{i.paid < i.amount_inr && <PaymentDialog inv={{ invoice_id: i.invoice_id, outstanding: i.amount_inr - i.paid, label: `invoice #${i.invoice_id}` }} asOf={asOf} />}</td>
                  </tr>
                );
              })}
              {invoices.length === 0 && <tr><td colSpan={6} className="py-6 text-center text-muted">No invoices yet. Invoice a confirmed deal to start tracking collection.</td></tr>}
            </tbody>
          </table>
        </section>
      </div>
    </>
  );
}
