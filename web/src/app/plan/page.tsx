import { getForecast } from "@/lib/forecast/server";
import { PageHeader } from "@/components/bits";
import { PlanView } from "@/components/PlanView";

export const maxDuration = 60;

export default async function PlanPage() {
  const initial = await getForecast();
  return (
    <>
      <PageHeader
        title="Plan"
        intro="Forecast of sponsorship cash received before the festival under business as usual, the base plan and the stretch plan. Calibrated live from the data; every assumption below can be changed."
      />
      <PlanView initial={JSON.parse(JSON.stringify(initial))} />
    </>
  );
}
