"use client";

import { Bar, CartesianGrid, ComposedChart, Legend, Line, ReferenceLine, ResponsiveContainer, Tooltip, XAxis, YAxis } from "recharts";
import type { Workload } from "@/lib/forecast/engine";

// Validated categorical palette (lightness, chroma, colour-blind separation, contrast all pass).
const SERIES = [
  { key: "sales", name: "Worked opportunities", color: "#3b5bab" },
  { key: "programme", name: "Strategy programmes", color: "#1f8a70" },
  { key: "prospecting", name: "Prospecting and screening", color: "#7d5bb5" },
  { key: "collections", name: "Invoicing and collection", color: "#c9852a" },
] as const;

const wk = (day: number) => `${Math.round(-day / 7)} wk`;
const h = (v: number) => `${Math.round(v)}h`;

export function WorkloadChart({ w }: { w: Workload }) {
  const data = w.weeks.map((x) => ({ ...x, label: wk(x.week_start_day) }));
  const top = Math.max(w.capacity_per_week, ...w.weeks.map((x) => x.p90)) * 1.1;
  return (
    <div className="h-72 w-full" role="img"
      aria-label={`Average team-hours needed each week, by type of work, against a capacity of ${Math.round(w.capacity_per_week)} hours a week. Peak week averages ${Math.round(w.peak_week_mean)} hours.`}>
      <ResponsiveContainer width="100%" height="100%" minWidth={280} debounce={50}>
        <ComposedChart data={data} margin={{ top: 8, right: 12, bottom: 0, left: -8 }} barCategoryGap="18%">
          <CartesianGrid stroke="#e6eaf1" vertical={false} />
          <XAxis dataKey="label" tick={{ fontSize: 12, fill: "#5d6779" }} tickLine={false} axisLine={{ stroke: "#dde2ec" }}
            label={{ value: "Weeks before the festival", position: "insideBottom", offset: -2, fontSize: 12, fill: "#5d6779" }} height={40} />
          <YAxis tick={{ fontSize: 12, fill: "#5d6779" }} tickLine={false} axisLine={false} domain={[0, Math.ceil(top / 10) * 10]} tickFormatter={h} />
          <Tooltip formatter={(v, name) => [h(Number(v)), name]} labelFormatter={(l) => `${l} before the festival`}
            contentStyle={{ borderRadius: 8, borderColor: "#dde2ec", fontSize: 13 }} cursor={{ fill: "#14213d", fillOpacity: 0.04 }} />
          <Legend wrapperStyle={{ fontSize: 13, paddingTop: 4 }} formatter={(v) => <span style={{ color: "#1d2433" }}>{v}</span>} />
          {SERIES.map((s, i) => (
            <Bar key={s.key} dataKey={s.key} name={s.name} stackId="h" fill={s.color} stroke="#ffffff" strokeWidth={2}
              radius={i === SERIES.length - 1 ? [4, 4, 0, 0] : 0} isAnimationActive={false} />
          ))}
          <Line dataKey="p90" name="Busy-case total (P90)" stroke="#14213d" strokeDasharray="2 3" strokeWidth={1.5} dot={false} isAnimationActive={false} />
          <ReferenceLine y={w.capacity_per_week} stroke="#b8402f" strokeWidth={2} strokeDasharray="6 4"
            label={{ value: `Team capacity ${h(w.capacity_per_week)}/week`, position: "insideTopLeft", fontSize: 12, fill: "#1d2433" }} />
        </ComposedChart>
      </ResponsiveContainer>
    </div>
  );
}
