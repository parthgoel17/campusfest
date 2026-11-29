import type { Metadata } from "next";
import { Suspense } from "react";
import "./globals.css";
import { Nav } from "@/components/Nav";
import { AsOfPicker } from "@/components/AsOfPicker";
import { Copilot } from "@/components/Copilot";
import { eventInfo, defaultAsOf } from "@/lib/db";

export const metadata: Metadata = {
  title: "CampusFest Sponsorship Growth Center",
  description: "Run, measure and act on the sponsorship campaign for CampusFest.",
};

export const dynamic = "force-dynamic";

export default async function RootLayout({ children }: { children: React.ReactNode }) {
  const ev = await eventInfo();
  const startDate = await defaultAsOf();
  const festival = new Date(ev.event_starts_at).toISOString().slice(0, 10);
  return (
    <html lang="en">
      <body>
        <div className="min-h-screen md:grid md:grid-cols-[220px_1fr]">
          <aside className="bg-ink px-3 py-5 text-white md:sticky md:top-0 md:h-screen">
            <div className="mb-6 px-3">
              <div className="text-base font-bold leading-tight">CampusFest</div>
              <div className="text-sm text-white/60">Sponsorship growth center</div>
            </div>
            <Suspense>
              <Nav />
            </Suspense>
            <div className="mt-8 hidden px-3 text-xs leading-relaxed text-white/50 md:block">
              Replaying the 2025 campaign for a festival on 12–13 April, Mumbai. All brands and people are fictional.
            </div>
          </aside>
          <div className="min-w-0">
            <header className="sticky top-0 z-20 border-b border-line bg-surface/95 px-5 py-3 backdrop-blur md:px-8">
              <Suspense>
                <AsOfPicker defaultAsOf={startDate} historyStart={ev.history_start} historyEnd={ev.history_end} festivalDate={festival} />
              </Suspense>
            </header>
            <main className="px-5 pb-24 pt-6 md:px-8">{children}</main>
          </div>
        </div>
        <Suspense>
          <Copilot defaultAsOf={startDate} />
        </Suspense>
      </body>
    </html>
  );
}
