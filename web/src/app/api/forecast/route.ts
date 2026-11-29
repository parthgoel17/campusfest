import { NextResponse } from "next/server";
import { getForecast, type ForecastParams } from "@/lib/forecast/server";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";
export const maxDuration = 60;

export async function GET() {
  return NextResponse.json(await getForecast());
}

export async function POST(req: Request) {
  try {
    const body = (await req.json()) as ForecastParams;
    return NextResponse.json(await getForecast(body));
  } catch (e) {
    return NextResponse.json({ error: e instanceof Error ? e.message : String(e) }, { status: 400 });
  }
}
