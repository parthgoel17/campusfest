import { getForecast } from "@/lib/forecast/server";
import { PageHeader } from "@/components/bits";
import { PlanView } from "@/components/PlanView";

export const maxDuration = 60;

export default async function PlanPage() {
  const initial = await getForecast();
  return (
    <>
      <PageHeader
        title="Forecast and bets"
        intro="How much sponsorship cash next year's festival can bank before opening day, what drives it, and which bets to make. Built from the 2025 data; try your own assumptions below."
      />
      <PlanView initial={JSON.parse(JSON.stringify(initial))} />
    </>
  );
}
