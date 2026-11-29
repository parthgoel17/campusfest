"use client";

import { useEffect, useRef } from "react";

/** One "Actions" menu per table row instead of a row of buttons. Closes on outside click, unless a dialog from it is open. */
export function RowMenu({ children, label = "Actions" }: { children: React.ReactNode; label?: string }) {
  const ref = useRef<HTMLDetailsElement>(null);
  useEffect(() => {
    const onDown = (e: MouseEvent) => {
      const el = ref.current;
      if (!el?.open || el.contains(e.target as Node)) return;
      if (el.querySelector("dialog[open]")) return;
      el.open = false;
    };
    document.addEventListener("mousedown", onDown);
    return () => document.removeEventListener("mousedown", onDown);
  }, []);
  return (
    <details ref={ref} className="relative inline-block">
      <summary className="btn cursor-pointer list-none py-1 [&::-webkit-details-marker]:hidden">{label} <span aria-hidden className="text-muted">▾</span></summary>
      <div className="absolute right-0 z-20 mt-1 flex w-48 flex-col rounded-md border border-line bg-white p-1 shadow-lg">{children}</div>
    </details>
  );
}

export const MENU_ITEM = "w-full rounded px-3 py-1.5 text-left text-sm hover:bg-surface";
