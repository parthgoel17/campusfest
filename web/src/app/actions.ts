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
    due: s(fd.get("due")), terms: s(fd.get("terms")), source: "app", actor: "user",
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
