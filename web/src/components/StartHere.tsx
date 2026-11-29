"use client";

import Link from "next/link";
import { useEffect, useState } from "react";

const KEY = "cf-start-here-hidden";

/** A four-step walkthrough of the insight-to-action loop, for anyone opening the app for the first time. */
export function StartHere({ q }: { q: string }) {
  const [hidden, setHidden] = useState<boolean | null>(null);
  useEffect(() => { try { setHidden(localStorage.getItem(KEY) === "1"); } catch { setHidden(false); } }, []);
  const hide = (v: boolean) => { setHidden(v); try { localStorage.setItem(KEY, v ? "1" : "0"); } catch { /* ignore */ } };
  if (hidden === null) return null;
  if (hidden) return <button type="button" className="mb-4 text-sm text-muted underline" onClick={() => hide(false)}>Show the four-step walkthrough</button>;

  const ask = (text: string) => window.dispatchEvent(new CustomEvent("copilot:ask", { detail: text }));
  const steps = [
    { n: 1, title: "See who is waiting", body: "Brands that qualified but never got a deal. In 2025 every won warm brand got one within 4 days.",
      action: <Link prefetch={false} href={`/brands${q}`} className="btn py-1">Open Brands to work</Link> },
    { n: 2, title: "Ask the copilot what to do", body: "It reads the same data, does the arithmetic and proposes tasks.",
      action: <button type="button" className="btn btn-primary py-1" onClick={() => ask("Which warm brands are waiting for a deal? Create tasks for the top three.")}>Ask the copilot</button> },
    { n: 3, title: "Confirm its tasks", body: "Nothing is created until you confirm. Confirmed tasks appear on Tasks with the evidence behind them.",
      action: <Link prefetch={false} href={`/tasks${q}`} className="btn py-1">Open Tasks</Link> },
    { n: 4, title: "Change the data, watch it update", body: "Move a deal to confirmed on Deals, then come back: the funnel, targets and the copilot's answers all change.",
      action: <Link prefetch={false} href={`/pipeline${q}`} className="btn py-1">Open Deals</Link> },
  ];
  return (
    <section className="panel mb-5 border-ink/15 p-5" aria-labelledby="start-h">
      <div className="mb-3 flex items-start justify-between gap-4">
        <div>
          <h2 id="start-h">Start here: one loop from insight to action</h2>
          <p className="text-sm text-muted">You are replaying the real 2025 campaign as it stood on the date in the top bar. Change the date to move through it.</p>
        </div>
        <button type="button" className="btn btn-ghost py-1 text-sm text-muted" onClick={() => hide(true)}>Hide</button>
      </div>
      <ol className="grid gap-3 md:grid-cols-2 xl:grid-cols-4">
        {steps.map((s) => (
          <li key={s.n} className="flex flex-col gap-2 rounded-lg border border-line bg-surface/60 p-3">
            <div className="flex items-baseline gap-2"><span className="text-sm font-bold text-muted">{s.n}</span><span className="font-semibold">{s.title}</span></div>
            <p className="flex-1 text-sm text-muted">{s.body}</p>
            <div>{s.action}</div>
          </li>
        ))}
      </ol>
    </section>
  );
}
