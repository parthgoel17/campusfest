"use server";

import { revalidatePath } from "next/cache";
import { writeFn } from "@/lib/db";

export type ActionResult<T = unknown> = { ok: true; data: T; warning?: string | null } | { ok: false; error: string };

async function run<T>(fn: string, args: Record<string, unknown>): Promise<ActionResult<T>> {
  try {
    const data = await writeFn<T>(fn, args);
    revalidatePath("/", "layout");
    const warning = (data as { warning?: string | null } | null)?.warning ?? null;
    return { ok: true, data, warning };
  } catch (e) {
    const msg = e instanceof Error ? e.message : String(e);
    return { ok: false, error: msg.replace(/^.*?ERROR:\s*/, "") };
  }
}

const n = (v: FormDataEntryValue | null) => (v === null || v === "" ? undefined : Number(v));
const s = (v: FormDataEntryValue | null) => (v === null || v === "" ? undefined : String(v));

export async function setStage(_: unknown, fd: FormData) {
  return run("app_set_opportunity_stage", {
    opportunity_id: s(fd.get("opportunity_id")), stage: s(fd.get("stage")), date: s(fd.get("date")),
    proposed_value: n(fd.get("proposed_value")), confirmed_value: n(fd.get("confirmed_value")),
    note: s(fd.get("note")), actor: "user",
  });
}

export async function setTier(_: unknown, fd: FormData) {
  return run("app_set_opportunity_tier", { opportunity_id: s(fd.get("opportunity_id")), tier_id: s(fd.get("tier_id")) ?? null, actor: "user" });
}

export async function setInvoicePromise(_: unknown, fd: FormData) {
  return run("app_set_invoice_promise", { invoice_id: n(fd.get("invoice_id")), promised: s(fd.get("promised")) ?? null, actor: "user" });
}

export async function createOpportunity(_: unknown, fd: FormData) {
  return run("app_create_opportunity", {
    brand_id: s(fd.get("brand_id")), sponsor_campaign_id: s(fd.get("sponsor_campaign_id")),
    support_type: s(fd.get("support_type")) ?? "cash", proposed_value: n(fd.get("proposed_value")),
    owner_id: s(fd.get("owner_id")), date: s(fd.get("date")), actor: "user",
  });
}

export async function setQualification(_: unknown, fd: FormData) {
  return run("app_set_qualification", {
    brand_id: s(fd.get("brand_id")), status: s(fd.get("status")), reason: s(fd.get("reason")),
    date: s(fd.get("date")), actor: "user",
  });
}

export async function createTask(_: unknown, fd: FormData) {
  return run("app_create_task", {
    title: s(fd.get("title")), description: s(fd.get("description")), owner_id: s(fd.get("owner_id")),
    due_date: s(fd.get("due_date")), priority: s(fd.get("priority")) ?? "medium",
    related_type: s(fd.get("related_type")), related_id: s(fd.get("related_id")),
    origin: s(fd.get("origin")) ?? "manual", evidence: s(fd.get("evidence")), actor: "user",
  });
}

export async function updateTask(taskId: number, fields: Record<string, string | null>) {
  return run("app_update_task", { task_id: taskId, fields, actor: "user" });
}

export async function setCampaignPlan(_: unknown, fd: FormData) {
  return run("app_set_campaign_plan", {
    campaign_id: s(fd.get("campaign_id")), status: s(fd.get("status")), decision: s(fd.get("decision")),
    rationale: s(fd.get("rationale")), budget_inr: n(fd.get("budget_inr")), actor: "user",
  });
}

export async function createInvoice(_: unknown, fd: FormData) {
  return run("app_create_invoice", {
    opportunity_id: s(fd.get("opportunity_id")), amount: n(fd.get("amount")), issued: s(fd.get("issued")),
    due: s(fd.get("due")), terms: s(fd.get("terms")), source: "app", actor: "user", promised: s(fd.get("promised")),
  });
}

export async function recordPayment(_: unknown, fd: FormData) {
  return run("app_record_payment", {
    invoice_id: n(fd.get("invoice_id")), amount: n(fd.get("amount")), received: s(fd.get("received")),
    source: "app", actor: "user",
  });
}

export async function resetToSource() {
  return run("app_reset_to_source", {});
}

export async function voidInvoice(invoiceId: number, reason: string) {
  return run("app_void_invoice", { invoice_id: invoiceId, reason, actor: "user" });
}

export async function createCampaign(_: unknown, fd: FormData) {
  return run("app_create_campaign", {
    name: s(fd.get("name")), channel: s(fd.get("channel")), owner_id: s(fd.get("owner_id")),
    start: s(fd.get("start")), end: s(fd.get("end")), objective: s(fd.get("objective")),
    audience: s(fd.get("audience")), budget_inr: n(fd.get("budget_inr")) ?? 0, status: s(fd.get("status")) ?? "experiment", actor: "user",
  });
}

export async function upsertBudgetLine(_: unknown, fd: FormData) {
  return run("app_upsert_budget_line", {
    line_id: n(fd.get("line_id")), category: s(fd.get("category")), strategy_id: fd.get("strategy_id") === null ? undefined : String(fd.get("strategy_id")),
    planned_inr: n(fd.get("planned_inr")), committed_inr: n(fd.get("committed_inr")), spent_inr: n(fd.get("spent_inr")),
    note: s(fd.get("note")), actor: "user",
  });
}

export async function setTeamMember(_: unknown, fd: FormData) {
  return run("app_set_team_member", {
    owner_id: s(fd.get("owner_id")), owner_name: s(fd.get("owner_name")), role: s(fd.get("role")),
    hours_per_week: n(fd.get("hours_per_week")), actor: "user",
  });
}

/** Save one person's hours for every strategy in one go; returns the last warning, if any. */
export async function setAllocations(_: unknown, fd: FormData): Promise<ActionResult> {
  const owner = s(fd.get("owner_id"));
  let last: ActionResult = { ok: true, data: null };
  for (const [k, v] of fd.entries()) {
    if (!k.startsWith("h_")) continue;
    last = await run("app_set_allocation", { owner_id: owner, strategy_id: k.slice(2), hours_per_week: Number(v || 0), actor: "user" });
    if (!last.ok) return last;
  }
  return last;
}
