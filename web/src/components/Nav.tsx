"use client";

import Link from "next/link";
import { usePathname, useSearchParams } from "next/navigation";

// Grouped by what the team is doing: running the campaign day to day, checking how it performs, planning ahead.
const GROUPS = [
  { label: "Run", items: [
    { href: "/", label: "Today" },
    { href: "/brands", label: "Brands to work" },
    { href: "/pipeline", label: "Deals" },
    { href: "/tasks", label: "Tasks" },
  ] },
  { label: "Measure", items: [
    { href: "/campaigns", label: "Campaigns" },
    { href: "/cash", label: "Cash" },
  ] },
  { label: "Plan", items: [
    { href: "/plan", label: "Forecast and bets" },
    { href: "/resources", label: "Budget and team" },
  ] },
];

export function Nav() {
  const path = usePathname();
  const sp = useSearchParams();
  const asOf = sp.get("asOf");
  const q = asOf ? `?asOf=${asOf}` : "";
  const link = (href: string, label: string, small = false) => {
    const active = href === "/" ? path === "/" : path.startsWith(href);
    return (
      <Link
        key={href}
        href={`${href}${q}`}
        // No prefetch: each prefetch is a server render with database reads, and many at once exhaust the connection pool.
        prefetch={false}
        aria-current={active ? "page" : undefined}
        className={`rounded-md px-3 ${small ? "py-1.5 text-xs" : "py-2 text-sm"} font-medium ${
          active ? "bg-white/12 text-white" : "text-white/70 hover:bg-white/8 hover:text-white"
        }`}
      >
        {label}
      </Link>
    );
  };
  return (
    <nav aria-label="Main" className="flex flex-col gap-4">
      {GROUPS.map((g) => (
        <div key={g.label} className="flex flex-col gap-0.5">
          <div className="px-3 pb-1 text-xs font-medium text-white/45">{g.label}</div>
          {g.items.map((it) => link(it.href, it.label))}
        </div>
      ))}
      <div className="flex flex-col gap-0.5 border-t border-white/10 pt-3">{link("/data", "Data and audit trail", true)}</div>
    </nav>
  );
}
