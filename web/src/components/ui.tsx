"use client";

import { useActionState, useEffect, useRef, useState } from "react";
import type { ActionResult } from "@/app/actions";

/** A button that opens a native <dialog> containing a form wired to a server action. */
export function ActionDialog({
  trigger, title, action, children, submitLabel, triggerClass = "btn", successText,
}: {
  trigger: React.ReactNode; title: string; submitLabel: string; triggerClass?: string; successText?: string;
  action: (prev: unknown, fd: FormData) => Promise<ActionResult>;
  children: React.ReactNode;
}) {
  const ref = useRef<HTMLDialogElement>(null);
  const [state, formAction, pending] = useActionState(action, null as ActionResult | null);
  const [shown, setShown] = useState<ActionResult | null>(null);

  useEffect(() => {
    if (!state) return;
    setShown(state);
    if (state.ok && !state.warning) {
      ref.current?.close();
    }
  }, [state]);

  return (
    <>
      <button type="button" className={triggerClass} onClick={() => { setShown(null); ref.current?.showModal(); }}>
        {trigger}
      </button>
      <dialog ref={ref} className="m-auto w-[min(92vw,480px)] rounded-[10px] border border-line p-0 shadow-xl backdrop:bg-ink/40">
        <form action={formAction} className="flex w-full flex-col gap-3 p-5">
          <h2>{title}</h2>
          {children}
          {shown && !shown.ok && <p role="alert" className="rounded-md bg-brick-soft px-3 py-2 text-sm text-brick">{shown.error}</p>}
          {shown && shown.ok && shown.warning && (
            <p role="status" className="rounded-md bg-amber-soft px-3 py-2 text-sm text-amber">Saved. {shown.warning}</p>
          )}
          {shown && shown.ok && successText && !shown.warning && <p role="status" className="text-sm text-teal">{successText}</p>}
          <div className="mt-1 flex justify-end gap-2">
            <button type="button" className="btn" onClick={() => ref.current?.close()}>Close</button>
            <button type="submit" className="btn btn-primary" disabled={pending}>{pending ? "Saving…" : submitLabel}</button>
          </div>
        </form>
      </dialog>
    </>
  );
}

export function Field({ label, children }: { label: string; children: React.ReactNode }) {
  return (
    <label className="field">
      <span>{label}</span>
      {children}
    </label>
  );
}
