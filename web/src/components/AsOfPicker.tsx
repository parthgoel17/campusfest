"use client";

import { usePathname, useRouter, useSearchParams } from "next/navigation";

type Props = { defaultAsOf: string; historyStart: string; festivalDate: string };

const PRESETS = [
  { d: "2025-02-15", label: "Mid Feb" },
  { d: "2025-03-14", label: "Day −29" },
  { d: "2025-04-11", label: "Festival eve" },
];

export function AsOfPicker({ defaultAsOf, historyStart, festivalDate }: Props) {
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
  const rel = days > 0 ? `${days} days before the festival` : days === 0 ? "festival day" : `${-days} days after the festival`;

  return (
    <div className="flex flex-wrap items-center gap-2">
      <label className="flex items-center gap-2 text-sm">
        <span className="text-muted">Viewing as of</span>
        <input
          type="date"
          className="input py-1"
          value={value}
          min={historyStart}
          max={defaultAsOf}
          onChange={(e) => e.target.value && go(e.target.value)}
        />
      </label>
      <span className="text-sm text-muted">{rel}</span>
      <div className="flex gap-1" role="group" aria-label="Jump to date">
        {PRESETS.map((p) => (
          <button key={p.d} type="button" className="btn btn-ghost py-1 text-muted" onClick={() => go(p.d)} aria-pressed={value === p.d}>
            {p.label}
          </button>
        ))}
        <button type="button" className="btn btn-ghost py-1 text-muted" onClick={() => go(defaultAsOf)} aria-pressed={value === defaultAsOf}>
          Latest
        </button>
      </div>
    </div>
  );
}
