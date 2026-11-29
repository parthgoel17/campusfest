"use client";

/** Opens the copilot with a question already sent. */
export function AskLink({ q, children = "Ask why", className = "" }: { q: string; children?: React.ReactNode; className?: string }) {
  return (
    <button type="button" className={`text-sm font-medium text-ink-2 underline decoration-line underline-offset-2 hover:decoration-ink ${className}`}
      onClick={() => window.dispatchEvent(new CustomEvent("copilot:ask", { detail: q }))}>
      {children}
    </button>
  );
}
