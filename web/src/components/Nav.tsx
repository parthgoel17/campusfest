"use client";

import Link from "next/link";
import { usePathname, useSearchParams } from "next/navigation";

const ITEMS = [
  { href: "/", label: "Overview" },
  { href: "/plan", label: "Plan" },
  { href: "/pipeline", label: "Pipeline" },
  { href: "/brands", label: "Brands to work" },
  { href: "/campaigns", label: "Campaigns" },
  { href: "/cash", label: "Cash" },
  { href: "/tasks", label: "Tasks" },
  { href: "/resources", label: "Budget & team" },
  { href: "/data", label: "Data & audit" },
];

export function Nav() {
  const path = usePathname();
  const sp = useSearchParams();
  const asOf = sp.get("asOf");
  const q = asOf ? `?asOf=${asOf}` : "";
  return (
    <nav aria-label="Main" className="flex flex-col gap-0.5">
      {ITEMS.map((it) => {
        const active = it.href === "/" ? path === "/" : path.startsWith(it.href);
        return (
          <Link
            key={it.href}
            href={`${it.href}${q}`}
            // No prefetch: every prefetch is a server render with database reads, and nine of them per page view
            // exhaust the connection pool.
            prefetch={false}
            aria-current={active ? "page" : undefined}
            className={`rounded-md px-3 py-2 text-sm font-medium ${
              active ? "bg-white/12 text-white" : "text-white/70 hover:bg-white/8 hover:text-white"
            }`}
          >
            {it.label}
          </Link>
        );
      })}
    </nav>
  );
}
