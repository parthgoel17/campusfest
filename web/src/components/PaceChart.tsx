"use client";

import { CartesianGrid, Legend, Line, LineChart, ResponsiveContainer, Tooltip, XAxis, YAxis } from "recharts";
import type { TimePoint } from "@/lib/types";

const fmt = (d: string) => new Date(`${d}T12:00:00+05:30`).toLocaleDateString("en-IN", { day: "numeric", month: "short" });

export function PaceChart({ data }: { data: TimePoint[] }) {
  return (
    <div className="h-64 w-full" role="img" aria-label="Qualified brands and confirmed partnerships against the target in force, week by week">
      <ResponsiveContainer>
        <LineChart data={data} margin={{ top: 8, right: 12, bottom: 0, left: -12 }}>
          <CartesianGrid stroke="#e6eaf1" vertical={false} />
          <XAxis dataKey="as_of" tickFormatter={fmt} tick={{ fontSize: 12, fill: "#5d6779" }} tickLine={false} axisLine={{ stroke: "#dde2ec" }} />
          <YAxis tick={{ fontSize: 12, fill: "#5d6779" }} tickLine={false} axisLine={false} allowDecimals={false} />
          <Tooltip labelFormatter={(l) => `As of ${fmt(String(l))}`} contentStyle={{ borderRadius: 8, borderColor: "#dde2ec", fontSize: 13 }} />
          <Legend wrapperStyle={{ fontSize: 13 }} />
          <Line type="monotone" dataKey="qualified_brands" name="Qualified brands" stroke="#2b3a5c" strokeWidth={2} dot={false} isAnimationActive={false} />
          <Line type="stepAfter" dataKey="qualified_brands_goal" name="Qualified goal" stroke="#2b3a5c" strokeDasharray="4 4" strokeWidth={1.5} dot={false} isAnimationActive={false} />
          <Line type="monotone" dataKey="confirmed_partnerships" name="Confirmed deals" stroke="#b97f00" strokeWidth={2.5} dot={false} isAnimationActive={false} />
          <Line type="stepAfter" dataKey="confirmed_partnerships_goal" name="Confirmed goal" stroke="#b97f00" strokeDasharray="4 4" strokeWidth={1.5} dot={false} isAnimationActive={false} />
        </LineChart>
      </ResponsiveContainer>
    </div>
  );
}
