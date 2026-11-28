import { stageLabel } from "@/lib/format";

const ALERT = {
  on_track: { label: "On track", cls: "bg-teal-soft text-teal" },
  at_risk: { label: "At risk", cls: "bg-amber-soft text-amber" },
  stalled: { label: "Stalled", cls: "bg-brick-soft text-brick" },
  closed: { label: "Closed", cls: "bg-surface text-muted" },
} as const;

export function AlertChip({ alert }: { alert: keyof typeof ALERT }) {
  const a = ALERT[alert];
  return <span className={`inline-block rounded-full px-2 py-0.5 text-xs font-semibold ${a.cls}`}>{a.label}</span>;
}

export function ChannelTag({ group }: { group: "warm" | "cold" }) {
  return (
    <span className={`inline-block rounded px-1.5 py-0.5 text-xs font-medium ${group === "warm" ? "bg-marigold-soft text-marigold-deep" : "bg-surface text-muted"}`}>
      {group === "warm" ? "Warm" : "Cold"}
    </span>
  );
}

export function StagePill({ stage }: { stage: string }) {
  const cls = stage === "partner_confirmed" ? "text-teal" : stage === "lost" || stage === "withdrawn" ? "text-brick" : "text-text";
  return <span className={`text-sm font-medium ${cls}`}>{stageLabel(stage)}</span>;
}

export function SourceTag({ source }: { source: string }) {
  if (source === "historical") return null;
  return (
    <span className="ml-1 rounded bg-ink/8 px-1.5 py-0.5 text-[11px] font-medium text-ink-2" title={`Entered ${source === "app" ? "in this app" : "as simulated demo data"}`}>
      {source === "app" ? "edited in app" : "simulated"}
    </span>
  );
}

export function PageHeader({ title, intro, actions }: { title: string; intro?: React.ReactNode; actions?: React.ReactNode }) {
  return (
    <div className="mb-6 flex flex-wrap items-end justify-between gap-4">
      <div className="max-w-3xl">
        <h1>{title}</h1>
        {intro && <p className="mt-1 text-muted">{intro}</p>}
      </div>
      {actions && <div className="flex gap-2">{actions}</div>}
    </div>
  );
}

export function Stat({ label, value, sub, tone }: { label: string; value: React.ReactNode; sub?: React.ReactNode; tone?: "good" | "bad" | "money" }) {
  const color = tone === "good" ? "text-teal" : tone === "bad" ? "text-brick" : tone === "money" ? "text-ink" : "text-text";
  return (
    <div className="panel px-4 py-3">
      <div className="text-sm text-muted">{label}</div>
      <div className={`nums mt-0.5 text-2xl font-bold ${color}`}>{value}</div>
      {sub && <div className="mt-0.5 text-sm text-muted">{sub}</div>}
    </div>
  );
}
