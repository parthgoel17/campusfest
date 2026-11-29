"use client";

import { usePathname, useRouter, useSearchParams } from "next/navigation";

type Props = { defaultAsOf: string; historyStart: string; historyEnd: string; festivalDate: string };

const MOMENTS = [
  { d: "2025-02-15", label: "Mid Feb" },
  { d: "2025-03-14", label: "14 Mar" },
  { d: "2025-04-11", label: "Festival eve" },
];

/** The replay control: every page shows the campaign exactly as it stood at the end of this date. */
export function AsOfPicker({ defaultAsOf, historyStart, historyEnd, festivalDate }: Props) {
  const router = useRouter();
  const path = usePathname();
  const sp = useSearchParams();
  const value = sp.get("asOf") ?? defaultAsOf;

  const go = (d: string) => {
    const next = new URLSearchParams(sp.toString());
    if (d === defaultAsOf) next.delete("asOf");
    else next.set("asOf", d);
    const qs = next.toString();
    router.push(qs ? `${path}?${qs}` : path);
  };

  const days = Math.round((Date.parse(`${festivalDate}T00:00:00Z`) - Date.parse(`${value}T00:00:00Z`)) / 86400000);
  const rel = days > 1 ? `${days} days to the festival` : days === 1 ? "the day before the festival" : days === 0 ? "festival day" : `${-days} days after the festival`;

  return (
    <div className="flex flex-wrap items-center gap-x-3 gap-y-2 xl:flex-nowrap">
      <label className="flex items-center gap-2 text-sm">
        <span className="font-semibold text-ink">Replaying 2025 as of</span>
        <input type="date" className="input py-1" value={value} min={historyStart} max={historyEnd}
          onChange={(e) => e.target.value && go(e.target.value)} />
      </label>
      <span className="whitespace-nowrap text-sm text-muted">{rel}</span>
      <div className="flex shrink-0 gap-0.5" role="group" aria-label="Jump to a moment in the campaign">
        {MOMENTS.map((m) => (
          <button key={m.d} type="button" className={`btn btn-ghost px-2 py-1 ${value === m.d ? "text-ink underline" : "text-muted"}`} onClick={() => go(m.d)} aria-pressed={value === m.d}>
            {m.label}
          </button>
        ))}
        <button type="button" className={`btn btn-ghost px-2 py-1 ${value === historyEnd ? "text-ink underline" : "text-muted"}`} onClick={() => go(historyEnd)} aria-pressed={value === historyEnd}>
          End of records
        </button>
      </div>
      <div className="ml-auto"><AskBar /></div>
    </div>
  );
}

/** Top-bar entry to the copilot: typing here opens the panel with the question already sent. */
function AskBar() {
  return (
    <form className="flex" role="search" aria-label="Ask the copilot"
      onSubmit={(e) => {
        e.preventDefault();
        const input = e.currentTarget.elements.namedItem("q") as HTMLInputElement;
        const q = input.value.trim();
        window.dispatchEvent(new CustomEvent("copilot:ask", { detail: q || null }));
        input.value = "";
      }}>
      <input name="q" className="input w-56 rounded-r-none py-1" placeholder="Ask the copilot" aria-label="Question for the copilot" />
      <button type="submit" className="btn btn-primary rounded-l-none py-1">Ask</button>
    </form>
  );
}
