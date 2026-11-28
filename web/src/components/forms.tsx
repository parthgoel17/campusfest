"use client";

import { useState, useTransition } from "react";
import { ActionDialog, Field } from "./ui";
import {
  createInvoice, createOpportunity, createTask, recordPayment, resetToSource, setCampaignPlan,
  setQualification, setStage, updateTask,
} from "@/app/actions";
import { STAGES, stageLabel, addDays } from "@/lib/format";

export type TeamMember = { owner_id: string; owner_name: string };
export type CampaignOpt = { sponsor_campaign_id: string; campaign_name: string };

function OwnerSelect({ team, value, name = "owner_id", allowEmpty = false }: { team: TeamMember[]; value?: string | null; name?: string; allowEmpty?: boolean }) {
  return (
    <select name={name} defaultValue={value ?? ""} className="input">
      {allowEmpty && <option value="">Unassigned</option>}
      {team.map((t) => <option key={t.owner_id} value={t.owner_id}>{t.owner_name}</option>)}
    </select>
  );
}

export function StageDialog({ opp, asOf }: {
  opp: { opportunity_id: string; opportunity_name: string; stage: string; proposed_value_inr: number }; asOf: string;
}) {
  const [stage, setStageV] = useState(opp.stage);
  return (
    <ActionDialog trigger="Update" triggerClass="btn py-1" title={`Update ${opp.opportunity_name}`} submitLabel="Save update" action={setStage}>
      <input type="hidden" name="opportunity_id" value={opp.opportunity_id} />
      <p className="text-sm text-muted">Saved as a new version of the deal&apos;s history, effective on the date below. Earlier snapshots are unchanged.</p>
      <Field label="Stage">
        <select name="stage" className="input" value={stage} onChange={(e) => setStageV(e.target.value)}>
          {STAGES.map((s) => <option key={s} value={s}>{stageLabel(s)}</option>)}
        </select>
      </Field>
      <div className="grid grid-cols-2 gap-3">
        <Field label="Proposed value (₹)"><input name="proposed_value" type="number" min={1} defaultValue={opp.proposed_value_inr} className="input" /></Field>
        {stage === "partner_confirmed" && (
          <Field label="Confirmed value (₹)"><input name="confirmed_value" type="number" min={1} defaultValue={opp.proposed_value_inr} className="input" /></Field>
        )}
      </div>
      <Field label="Effective date"><input name="date" type="date" defaultValue={asOf} className="input" required /></Field>
      <Field label="Note (optional)"><input name="note" className="input" placeholder="e.g. Sponsor approved budget on call" /></Field>
    </ActionDialog>
  );
}

export function TaskDialog({ team, asOf, defaults, trigger = "Add task", triggerClass = "btn py-1" }: {
  team: TeamMember[]; asOf: string; trigger?: string; triggerClass?: string;
  defaults?: { title?: string; related_type?: string; related_id?: string; owner_id?: string | null; evidence?: string; priority?: string };
}) {
  return (
    <ActionDialog trigger={trigger} triggerClass={triggerClass} title="Add task" submitLabel="Add task" action={createTask}>
      <Field label="Title"><input name="title" required className="input" defaultValue={defaults?.title} /></Field>
      <Field label="Details"><textarea name="description" rows={2} className="input" /></Field>
      <div className="grid grid-cols-3 gap-3">
        <Field label="Owner"><OwnerSelect team={team} value={defaults?.owner_id} allowEmpty /></Field>
        <Field label="Due"><input name="due_date" type="date" className="input" defaultValue={addDays(asOf, 2)} /></Field>
        <Field label="Priority">
          <select name="priority" className="input" defaultValue={defaults?.priority ?? "medium"}>
            <option value="high">High</option><option value="medium">Medium</option><option value="low">Low</option>
          </select>
        </Field>
      </div>
      {defaults?.related_type && (
        <>
          <input type="hidden" name="related_type" value={defaults.related_type} />
          <input type="hidden" name="related_id" value={defaults.related_id} />
          <p className="text-sm text-muted">Linked to {defaults.related_type} {defaults.related_id}</p>
        </>
      )}
      {defaults?.evidence && <input type="hidden" name="evidence" value={defaults.evidence} />}
    </ActionDialog>
  );
}

export function CreateOppDialog({ brand, campaigns, team, asOf }: {
  brand: { brand_id: string; brand_name: string; sponsor_campaign_id: string }; campaigns: CampaignOpt[]; team: TeamMember[]; asOf: string;
}) {
  return (
    <ActionDialog trigger="Open deal" triggerClass="btn btn-primary py-1" title={`Open a deal with ${brand.brand_name}`} submitLabel="Open deal" action={createOpportunity}>
      <input type="hidden" name="brand_id" value={brand.brand_id} />
      <div className="grid grid-cols-2 gap-3">
        <Field label="Proposed value (₹)"><input name="proposed_value" type="number" min={1} defaultValue={90000} className="input" required /></Field>
        <Field label="Type">
          <select name="support_type" className="input"><option value="cash">Cash</option><option value="in_kind">In-kind</option></select>
        </Field>
      </div>
      <Field label="Source campaign">
        <select name="sponsor_campaign_id" className="input" defaultValue={brand.sponsor_campaign_id}>
          {campaigns.map((c) => <option key={c.sponsor_campaign_id} value={c.sponsor_campaign_id}>{c.campaign_name}</option>)}
        </select>
      </Field>
      <div className="grid grid-cols-2 gap-3">
        <Field label="Owner"><OwnerSelect team={team} /></Field>
        <Field label="Effective date"><input name="date" type="date" defaultValue={asOf} className="input" required /></Field>
      </div>
      <p className="text-sm text-muted">₹90,000 is the median value of confirmed deals; adjust to the package you are proposing.</p>
    </ActionDialog>
  );
}

export function QualificationDialog({ brand, asOf }: { brand: { brand_id: string; brand_name: string }; asOf: string }) {
  return (
    <ActionDialog trigger="Change status" triggerClass="btn btn-ghost py-1" title={`Qualification for ${brand.brand_name}`} submitLabel="Save status" action={setQualification}>
      <input type="hidden" name="brand_id" value={brand.brand_id} />
      <Field label="Status">
        <select name="status" className="input" defaultValue="qualified">
          {["qualified", "engaged", "unqualified", "dormant"].map((s) => <option key={s} value={s}>{s[0].toUpperCase() + s.slice(1)}</option>)}
        </select>
      </Field>
      <Field label="Reason"><input name="reason" className="input" required placeholder="What changed?" /></Field>
      <Field label="Effective date"><input name="date" type="date" defaultValue={asOf} className="input" required /></Field>
    </ActionDialog>
  );
}

export function CampaignPlanDialog({ c }: {
  c: { sponsor_campaign_id: string; campaign_name: string; plan_status: string; plan_decision: string | null; plan_rationale: string | null; plan_budget_inr: number };
}) {
  return (
    <ActionDialog trigger="Decide" triggerClass="btn py-1" title={`Decision for ${c.campaign_name}`} submitLabel="Save decision" action={setCampaignPlan}>
      <input type="hidden" name="campaign_id" value={c.sponsor_campaign_id} />
      <div className="grid grid-cols-2 gap-3">
        <Field label="Decision">
          <select name="decision" className="input" defaultValue={c.plan_decision ?? "hold"}>
            <option value="scale">Scale</option><option value="change">Change</option><option value="stop">Stop</option><option value="hold">Hold</option>
          </select>
        </Field>
        <Field label="Status">
          <select name="status" className="input" defaultValue={c.plan_status}>
            <option value="active">Active</option><option value="experiment">Experiment</option><option value="paused">Paused</option><option value="stopped">Stopped</option>
          </select>
        </Field>
      </div>
      <Field label="Rationale"><textarea name="rationale" rows={3} className="input" defaultValue={c.plan_rationale ?? ""} required placeholder="Cite the numbers behind the decision" /></Field>
      <Field label="Budget (₹)"><input name="budget_inr" type="number" min={0} defaultValue={c.plan_budget_inr} className="input" /></Field>
    </ActionDialog>
  );
}

export function InvoiceDialog({ deal, asOf }: { deal: { opportunity_id: string; opportunity_name: string; confirmed_value_inr: number; invoiced_inr: number }; asOf: string }) {
  const left = deal.confirmed_value_inr - deal.invoiced_inr;
  return (
    <ActionDialog trigger="Invoice" triggerClass="btn py-1" title={`Invoice ${deal.opportunity_name}`} submitLabel="Create invoice" action={createInvoice}>
      <input type="hidden" name="opportunity_id" value={deal.opportunity_id} />
      <div className="grid grid-cols-2 gap-3">
        <Field label="Amount (₹)"><input name="amount" type="number" min={1} max={left} defaultValue={left} className="input" required /></Field>
        <Field label="Terms">
          <select name="terms" className="input"><option>100% on confirmation</option><option>50% advance</option><option>50% balance before festival</option></select>
        </Field>
        <Field label="Issued"><input name="issued" type="date" defaultValue={asOf} className="input" required /></Field>
        <Field label="Due"><input name="due" type="date" defaultValue={addDays(asOf, 7)} className="input" required /></Field>
      </div>
    </ActionDialog>
  );
}

export function PaymentDialog({ inv, asOf }: { inv: { invoice_id: number; outstanding: number; label: string }; asOf: string }) {
  return (
    <ActionDialog trigger="Record payment" triggerClass="btn py-1" title={`Payment for ${inv.label}`} submitLabel="Record payment" action={recordPayment}>
      <input type="hidden" name="invoice_id" value={inv.invoice_id} />
      <div className="grid grid-cols-2 gap-3">
        <Field label="Amount received (₹)"><input name="amount" type="number" min={1} max={inv.outstanding} defaultValue={inv.outstanding} className="input" required /></Field>
        <Field label="Received on"><input name="received" type="date" defaultValue={asOf} className="input" required /></Field>
      </div>
      <p className="text-sm text-muted">Record only money that has reached the festival&apos;s account.</p>
    </ActionDialog>
  );
}

export function TaskStatus({ id, status }: { id: number; status: string }) {
  const [pending, start] = useTransition();
  const [err, setErr] = useState<string | null>(null);
  return (
    <span>
      <select aria-label="Task status" className="input py-0.5" defaultValue={status} disabled={pending}
        onChange={(e) => start(async () => { const r = await updateTask(id, { status: e.target.value }); setErr(r.ok ? null : r.error); })}>
        <option value="todo">To do</option><option value="in_progress">In progress</option><option value="done">Done</option><option value="cancelled">Cancelled</option>
      </select>
      {err && <span className="ml-2 text-xs text-brick">{err}</span>}
    </span>
  );
}

export function ResetButton() {
  const [pending, start] = useTransition();
  const [msg, setMsg] = useState<string | null>(null);
  return (
    <div className="flex items-center gap-3">
      <button type="button" className="btn" disabled={pending}
        onClick={() => {
          if (!window.confirm("Remove every edit, task, invoice and payment made in the app and return to the source data?")) return;
          start(async () => { const r = await resetToSource(); setMsg(r.ok ? "Reset to the source data." : r.error); });
        }}>
        {pending ? "Resetting…" : "Reset to source data"}
      </button>
      {msg && <span role="status" className="text-sm text-muted">{msg}</span>}
    </div>
  );
}
