export type PackageFillData = {
  as_of: string;
  tiers: {
    tier_id: string; label: string; capacity: number; price_inr: number; confirmed: number; open_deals: number;
    expected_pipeline: number; remaining_slots: number; expected_fill: number | null;
    status: "sold_out" | "over_90" | "from_70_to_90" | "under_70"; action: string; over_capacity: boolean;
  }[];
  total: { capacity: number; confirmed: number; expected: number };
  deals_with_tier_set: number; deals_with_tier_inferred: number; deals_below_cheapest_package: number; confirmed_in_kind: number;
  deals: { opportunity_id: string; tier: string | null; tier_set: boolean; stage: string; p_close: number | null }[];
  note: string;
};

const STATUS = {
  sold_out: { label: "Sold out", cls: "bg-brick-soft text-brick" },
  over_90: { label: "Over 90% expected", cls: "bg-amber-soft text-amber" },
  from_70_to_90: { label: "70–90% expected", cls: "bg-marigold-soft text-marigold-deep" },
  under_70: { label: "Under 70% expected", cls: "bg-teal-soft text-teal" },
} as const;

// Same validated categorical blues as the workload chart; identity is also written out in each row's text.
const CONFIRMED = "#3b5bab";
const EXPECTED = "#9fb2dc";

export function PackageFill({ data }: { data: PackageFillData }) {
  return (
    <section className="panel mb-5 p-5" aria-labelledby="fill-h">
      <div className="mb-1 flex flex-wrap items-baseline justify-between gap-2">
        <h2 id="fill-h">Package fill</h2>
        <p className="text-sm text-muted">{data.total.confirmed} of {data.total.capacity} packages signed, {data.total.expected.toFixed(1)} expected with the pipeline</p>
      </div>
      <p className="mb-3 text-sm text-muted">
        Expected fill = signed deals plus each open deal&apos;s chance of closing, over the tier&apos;s capacity. Chances come only from deals already closed by this date.
        {" "}{data.deals_with_tier_inferred} deals use a package inferred from their value; {data.deals_with_tier_set} have one set by hand.
      </p>
      <div className="flex items-center gap-4 pb-2 text-sm text-muted" aria-hidden>
        <span className="flex items-center gap-1.5"><span className="inline-block h-3 w-3 rounded-sm" style={{ background: CONFIRMED }} />Signed</span>
        <span className="flex items-center gap-1.5"><span className="inline-block h-3 w-3 rounded-sm" style={{ background: EXPECTED }} />Expected from open deals</span>
      </div>
      <div className="overflow-x-auto">
        <table className="data">
          <thead><tr><th>Package</th><th className="w-72">Fill</th><th className="num">Signed</th><th className="num">Expected</th><th className="num">Slots left</th><th>Status and action</th></tr></thead>
          <tbody>
            {data.tiers.map((t) => {
              const cap = Math.max(1, t.capacity);
              const signedPct = Math.min(100, (t.confirmed / cap) * 100);
              const expPct = Math.min(100 - signedPct, (t.expected_pipeline / cap) * 100);
              const st = STATUS[t.status];
              return (
                <tr key={t.tier_id}>
                  <td><div className="font-medium">{t.label}</div><div className="text-xs text-muted">₹{t.price_inr.toLocaleString("en-IN")}, {t.capacity} slot{t.capacity === 1 ? "" : "s"}</div></td>
                  <td>
                    <div className="flex h-3 w-64 overflow-hidden rounded-sm bg-surface" role="img"
                      aria-label={`${t.label}: ${t.confirmed} signed and ${t.expected_pipeline.toFixed(1)} expected of ${t.capacity}`}>
                      <div style={{ width: `${signedPct}%`, background: CONFIRMED }} />
                      {expPct > 0 && <div style={{ width: `${expPct}%`, background: EXPECTED, borderLeft: signedPct > 0 ? "2px solid #fff" : undefined }} />}
                    </div>
                    <div className="nums mt-1 text-xs text-muted">{t.expected_fill === null ? "—" : `${Math.round(t.expected_fill * 100)}% expected`}</div>
                  </td>
                  <td className="num">{t.confirmed}{t.over_capacity && <div className="text-xs text-brick">over capacity</div>}</td>
                  <td className="num">{t.expected_pipeline.toFixed(1)}<div className="text-xs text-muted">{t.open_deals} open</div></td>
                  <td className="num">{t.remaining_slots}</td>
                  <td className="max-w-72"><span className={`rounded-full px-2 py-0.5 text-xs font-semibold ${st.cls}`}>{st.label}</span><div className="mt-1 text-xs text-muted">{t.action}</div></td>
                </tr>
              );
            })}
          </tbody>
        </table>
      </div>
      <p className="mt-2 text-xs text-muted">
        {data.deals_below_cheapest_package > 0 && `${data.deals_below_cheapest_package} cash deals are below the cheapest package or have no value yet and are not counted. `}
        {data.confirmed_in_kind} in-kind partnerships signed; by policy in-kind takes no package except up to 2 unsold stalls. Expected fill is a forecast, not a reservation.
      </p>
    </section>
  );
}
