"use client";

import { useEffect, useRef, useState, useTransition } from "react";
import { usePathname, useSearchParams } from "next/navigation";
import { createTask, setCampaignPlan } from "@/app/actions";
import { Markdown } from "./Markdown";

type TraceItem = { tool: string; args: Record<string, unknown>; ok: boolean; summary?: string };
type Proposal =
  | { kind: "task"; id: string; title: string; description?: string; owner_id?: string; due_date?: string; priority?: string; related_type?: string; related_id?: string; evidence: string }
  | { kind: "campaign_decision"; id: string; campaign_id: string; decision: string; status?: string; rationale: string };
type Msg = { role: "user" | "assistant"; text: string; trace?: TraceItem[]; proposals?: Proposal[]; asOf?: string; error?: boolean };

// Starter questions tailored to the page being viewed.
const STARTERS: Record<string, string[]> = {
  "/": [
    "What should we do this week to bring in more cash before the festival?",
    "Which warm brands are waiting for a deal? Create tasks for the top three.",
    "How are we doing against our targets?",
    "How much sponsorship cash have we actually collected?",
  ],
  "/plan": [
    "Explain the base plan in plain words: what drives the extra cash?",
    "What if referrals only grow 10% instead of 30%?",
    "Can the team handle the stretch plan?",
    "Which bet would you cut first, and why?",
  ],
  "/pipeline": [
    "Which deals are stalled, and what should we do about each?",
    "Which packages are close to selling out?",
    "Where do deals get stuck longest?",
  ],
  "/brands": [
    "Which waiting brands should we work first? Create tasks for them.",
    "Why do warm brands matter more than cold ones here?",
  ],
  "/campaigns": [
    "Which campaigns should we scale, change or stop? Show the evidence.",
    "Do follow-up messages work?",
    "Compare warm introductions with cold email.",
  ],
  "/cash": [
    "How much sponsorship cash have we actually collected?",
    "Which confirmed deals still need an invoice? Create tasks.",
    "If sponsors pay in 60 days, how much arrives before the festival?",
  ],
  "/tasks": ["Which tasks are overdue, and who owns them?", "What should we add to the task list this week?"],
  "/resources": ["Are we over budget or over capacity anywhere?", "How should we reallocate team hours?"],
  "/data": ["What can't the source data tell us?", "What did you clean in the data, and why?"],
};
const KEY = "cf-copilot-v1";

function toolLabel(t: TraceItem) {
  const a = Object.entries(t.args).filter(([k]) => k !== "query" && k !== "evidence").map(([k, v]) => `${k}=${v}`).join(", ");
  return `${t.tool.replaceAll("_", " ")}${a ? ` (${a})` : ""}${t.summary ? `: ${t.summary}` : ""}`;
}

function ProposalCard({ p }: { p: Proposal }) {
  const [state, setState] = useState<{ ok: boolean; text: string } | null>(null);
  const [pending, start] = useTransition();
  const confirm = () => start(async () => {
    const fd = new FormData();
    if (p.kind === "task") {
      Object.entries({ title: p.title, description: p.description, owner_id: p.owner_id, due_date: p.due_date, priority: p.priority,
        related_type: p.related_type, related_id: p.related_id, evidence: p.evidence, origin: "copilot" })
        .forEach(([k, v]) => v && fd.set(k, v));
      const r = await createTask(null, fd);
      setState(r.ok ? { ok: true, text: `Created task #${(r.data as { task_id: number }).task_id}` } : { ok: false, text: r.error });
    } else {
      Object.entries({ campaign_id: p.campaign_id, decision: p.decision, status: p.status, rationale: p.rationale })
        .forEach(([k, v]) => v && fd.set(k, v));
      const r = await setCampaignPlan(null, fd);
      setState(r.ok ? { ok: true, text: "Decision saved" } : { ok: false, text: r.error });
    }
  });
  return (
    <div className="mt-2 rounded-lg border border-marigold/60 bg-marigold-soft/60 p-3 text-sm">
      {p.kind === "task" ? (
        <>
          <div className="font-semibold">Proposed task: {p.title}</div>
          {p.description && <div className="mt-0.5">{p.description}</div>}
          <div className="mt-1 text-xs text-muted">
            {[p.owner_id && `Owner ${p.owner_id}`, p.due_date && `due ${p.due_date}`, p.priority && `${p.priority} priority`, p.related_type && `linked to ${p.related_type} ${p.related_id}`].filter(Boolean).join(", ")}
          </div>
          <div className="mt-1 text-xs text-muted">Evidence: {p.evidence}</div>
        </>
      ) : (
        <>
          <div className="font-semibold">Proposed decision: {p.decision} {p.campaign_id}{p.status ? ` (${p.status})` : ""}</div>
          <div className="mt-0.5 text-xs text-muted">{p.rationale}</div>
        </>
      )}
      <div className="mt-2 flex items-center gap-2">
        {!state?.ok && (
          <button type="button" className="btn btn-primary py-1" onClick={confirm} disabled={pending}>
            {pending ? "Saving…" : p.kind === "task" ? "Create task" : "Save decision"}
          </button>
        )}
        {state && <span className={`text-xs ${state.ok ? "text-teal" : "text-brick"}`}>{state.text}</span>}
      </div>
    </div>
  );
}

export function Copilot({ defaultAsOf }: { defaultAsOf: string }) {
  const sp = useSearchParams();
  const path = usePathname();
  const asOf = sp.get("asOf");
  const viewing = asOf ?? defaultAsOf;
  const starters = STARTERS[Object.keys(STARTERS).find((k) => k !== "/" && path.startsWith(k)) ?? "/"];
  const [open, setOpen] = useState(false);
  const [msgs, setMsgs] = useState<Msg[]>([]);
  const [history, setHistory] = useState<unknown[]>([]);
  const [input, setInput] = useState("");
  const [busy, setBusy] = useState(false);
  const endRef = useRef<HTMLDivElement>(null);
  const inputRef = useRef<HTMLTextAreaElement>(null);

  useEffect(() => {
    try {
      const s = sessionStorage.getItem(KEY);
      if (s) { const v = JSON.parse(s); setMsgs(v.msgs ?? []); setHistory(v.history ?? []); }
    } catch { /* storage unavailable */ }
  }, []);
  useEffect(() => {
    try { sessionStorage.setItem(KEY, JSON.stringify({ msgs, history })); } catch { /* ignore */ }
    endRef.current?.scrollIntoView({ block: "end" });
  }, [msgs, history]);
  useEffect(() => { if (open) inputRef.current?.focus(); }, [open]);
  // Opened from the top bar or an "Ask why" link elsewhere in the app, optionally with a question to send.
  const sendRef = useRef<(t: string) => void>(() => {});
  useEffect(() => {
    const onAsk = (e: Event) => { setOpen(true); const q = (e as CustomEvent<string | null>).detail; if (q) sendRef.current(q); };
    window.addEventListener("copilot:ask", onAsk);
    return () => window.removeEventListener("copilot:ask", onAsk);
  }, []);

  async function send(text: string) {
    if (!text.trim() || busy) return;
    setInput("");
    setMsgs((m) => [...m, { role: "user", text }]);
    setBusy(true);
    try {
      const res = await fetch("/api/copilot", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ message: text, history, asOf }) });
      const j = await res.json();
      if (!res.ok) throw new Error(j.error ?? `Request failed (${res.status})`);
      setHistory(j.history);
      setMsgs((m) => [...m, { role: "assistant", text: j.reply || "(no text)", trace: j.trace, proposals: j.proposals, asOf: j.asOf }]);
    } catch (e) {
      setMsgs((m) => [...m, { role: "assistant", text: e instanceof Error ? e.message : String(e), error: true }]);
    } finally {
      setBusy(false);
    }
  }

  sendRef.current = send;
  const label = new Date(`${viewing}T00:00:00`).toLocaleDateString("en-IN", { day: "numeric", month: "short", year: "numeric" });

  return (
    <>
      {!open && (
        <button type="button" onClick={() => setOpen(true)} className="btn btn-primary fixed bottom-5 right-5 z-30 px-4 py-2.5 shadow-lg">
          Ask the copilot
        </button>
      )}
      {open && (
        <aside aria-label="Growth copilot" className="fixed inset-y-0 right-0 z-40 flex w-full max-w-[460px] flex-col border-l border-line bg-white shadow-2xl">
          <div className="flex items-center justify-between border-b border-line px-4 py-3">
            <div>
              <div className="font-semibold">Growth copilot</div>
              <div className="text-xs text-muted">Uses the app&apos;s data as of {label} and the saved plan settings. It creates tasks only when you confirm.</div>
            </div>
            <div className="flex gap-1">
              <button type="button" className="btn btn-ghost py-1 text-sm" onClick={() => { setMsgs([]); setHistory([]); }}>New chat</button>
              <button type="button" className="btn btn-ghost py-1 text-sm" onClick={() => setOpen(false)} aria-label="Close copilot">Close</button>
            </div>
          </div>
          <div className="flex-1 overflow-y-auto px-4 py-3" aria-live="polite">
            {msgs.length === 0 && (
              <div className="flex flex-col gap-2">
                <p className="text-sm text-muted">Ask about performance, bottlenecks or what to do next. It answers from this app&apos;s data, does the arithmetic, and says when the data can&apos;t answer. Try one of these:</p>
                {starters.map((s) => (
                  <button key={s} type="button" className="rounded-lg border border-line px-3 py-2 text-left text-sm hover:border-ink-2" onClick={() => send(s)}>{s}</button>
                ))}
              </div>
            )}
            {msgs.map((m, i) => (
              <div key={i} className={`mb-4 ${m.role === "user" ? "flex justify-end" : ""}`}>
                {m.role === "user" ? (
                  <div className="max-w-[85%] rounded-lg bg-ink px-3 py-2 text-sm text-white">{m.text}</div>
                ) : (
                  <div className={`text-sm ${m.error ? "text-brick" : ""}`}>
                    {m.trace && m.trace.length > 0 && (
                      <details className="mb-2 text-xs text-muted">
                        <summary className="cursor-pointer">Checked {m.trace.length} data source{m.trace.length > 1 ? "s" : ""}{m.asOf ? ` as of ${m.asOf}` : ""}</summary>
                        <ul className="mt-1 list-disc pl-4">{m.trace.map((t, j) => <li key={j} className={t.ok ? "" : "text-brick"}>{toolLabel(t)}</li>)}</ul>
                      </details>
                    )}
                    <Markdown text={m.text} />
                    {m.proposals?.map((p) => <ProposalCard key={p.id} p={p} />)}
                  </div>
                )}
              </div>
            ))}
            {busy && <div className="text-sm text-muted">Checking the data…</div>}
            <div ref={endRef} />
          </div>
          <form className="border-t border-line p-3" onSubmit={(e) => { e.preventDefault(); send(input); }}>
            <label htmlFor="copilot-input" className="sr-only">Message</label>
            <textarea id="copilot-input" ref={inputRef} rows={2} value={input} onChange={(e) => setInput(e.target.value)}
              onKeyDown={(e) => { if (e.key === "Enter" && !e.shiftKey) { e.preventDefault(); send(input); } }}
              placeholder="Ask a question or a follow-up" className="input w-full resize-none" />
            <div className="mt-2 flex justify-end">
              <button type="submit" className="btn btn-primary" disabled={busy || !input.trim()}>Send</button>
            </div>
          </form>
        </aside>
      )}
    </>
  );
}
