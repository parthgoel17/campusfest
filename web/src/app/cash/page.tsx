import { readFn, sql } from "@/lib/db";
import { resolveAsOf, type SearchParams } from "@/lib/asof";
import { day, rupees } from "@/lib/format";
import type { CashSummary } from "@/lib/types";
import { PageHeader, Stat } from "@/components/bits";
import { InvoiceDialog, PaymentDialog, VoidInvoiceButton } from "@/components/forms";

type Inv = { invoice_id: number; opportunity_id: string; opportunity_name: string; amount_inr: number; issued_at: string; due_at: string; terms: string | null; source: string; status: string; paid: number; payments: number };

const short = (n: string) => n.replace(" festival partnership", "");

export default async function Cash({ searchParams }: { searchParams: SearchParams }) {
  const asOf = await resolveAsOf(searchParams);
  const cash = await readFn<CashSummary>("cash_summary", asOf);
  const invoices = (await sql`
    SELECT i.invoice_id, i.opportunity_id, o.opportunity_name, i.amount_inr, i.issued_at, i.due_at, i.terms, i.source, i.status,
           coalesce((SELECT sum(amount_inr) FROM payments p WHERE p.invoice_id=i.invoice_id AND p.received_at < cf_cutoff(${asOf}::date)),0) AS paid,
           (SELECT count(*) FROM payments p WHERE p.invoice_id=i.invoice_id) AS payments
    FROM invoices i JOIN opportunities o USING(opportunity_id)
    WHERE i.issued_at < cf_cutoff(${asOf}::date) ORDER BY i.issued_at`) as unknown as Inv[];
  const anySim = cash.collected_before_festival_simulated_inr > 0;

  return (
    <>
      <PageHeader title="Cash"
        intro="The objective is cash received before the festival opens on 12 April. Confirmed value is a promise; only receipts dated before the festival count toward the goal." />

      <section aria-labelledby="four-h" className="mb-5">
        <h2 id="four-h" className="sr-only">Four kinds of cash figure</h2>
        <div className="grid grid-cols-2 gap-3 lg:grid-cols-4">
          <Stat label="Confirmed cash value" value={rupees(cash.confirmed_cash_value_inr, { compact: true })}
            sub={`${cash.confirmed_cash_deals} deals, from the source data`} tone="money" />
          <Stat label="Historical receipts" value="Unknown" sub="Not in the source data" />
          <Stat label="Recorded before the festival" value={rupees(cash.collected_before_festival_recorded_inr, { compact: true })}
            sub="Receipts entered in this app" tone={cash.collected_before_festival_recorded_inr > 0 ? "good" : undefined} />
          <Stat label="Simulated before the festival" value={anySim ? rupees(cash.collected_before_festival_simulated_inr, { compact: true }) : "None"}
            sub="Demo ledger, not real money" />
        </div>
        <p className="mt-2 text-sm text-muted">
          These are four different measurements and are never added together. A projected pre-festival figure will come from the Plan page forecast.
        </p>
      </section>

      <div className="mb-5 grid grid-cols-2 gap-3 lg:grid-cols-5">
        <Stat label="Not yet invoiced" value={rupees(cash.uninvoiced_confirmed_inr, { compact: true })} sub={`${cash.deals_without_invoice} deals with no invoice`} tone={cash.uninvoiced_confirmed_inr > 0 ? "bad" : undefined} />
        <Stat label="Invoiced" value={rupees(cash.invoiced_inr, { compact: true })} />
        <Stat label="Outstanding" value={rupees(cash.outstanding_inr, { compact: true })} />
        <Stat label="Overdue" value={rupees(cash.overdue_inr, { compact: true })} tone={cash.overdue_inr > 0 ? "bad" : undefined} />
        <Stat label="Received after the festival" value={rupees(cash.collected_after_festival_inr, { compact: true })} sub="Counts in total cash, not the goal" />
      </div>

      {cash.receipts_on_unconfirmed_deals.length > 0 && (
        <div role="status" className="mb-5 rounded-[10px] border border-brick/40 bg-brick-soft px-4 py-3 text-sm">
          <span className="font-semibold text-brick">Receipts held on deals that are no longer confirmed: </span>
          {cash.receipts_on_unconfirmed_deals.map((r) => `${short(r.opportunity_name)} (${r.stage}, ${rupees(r.received_inr)})`).join("; ")}.
          The receipts are kept; agree a refund or replacement deliverable with the sponsor.
        </div>
      )}

      <div className="grid gap-5 xl:grid-cols-2">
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
            <thead><tr><th>Invoice</th><th>Issued</th><th>Due</th><th className="num">Amount</th><th className="num">Paid</th><th></th></tr></thead>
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
                    <td className="num">{rupees(i.amount_inr)}</td>
                    <td className="num">{rupees(i.paid)}</td>
                    <td className="whitespace-nowrap">
                      {i.status !== "void" && i.paid < i.amount_inr && (
                        <div className="flex gap-1">
                          <PaymentDialog inv={{ invoice_id: i.invoice_id, outstanding: i.amount_inr - i.paid, label: `invoice #${i.invoice_id}` }} asOf={asOf} />
                          {i.payments === 0 && <VoidInvoiceButton id={i.invoice_id} />}
                        </div>
                      )}
                    </td>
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
