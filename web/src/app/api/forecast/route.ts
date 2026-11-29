import { NextResponse } from "next/server";
import { getForecast, saveSettings } from "@/lib/forecast/server";
import { ValidationError } from "@/lib/forecast/validate";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";
export const maxDuration = 60;

/** The forecast for the saved Plan settings (the same one the copilot uses). */
export async function GET() {
  return NextResponse.json(await getForecast());
}

/**
 * { settings }            validate, save as the Plan settings, and return the forecast
 * { reset: true }         clear the saved settings (back to defaults) and return the forecast
 * { preview: settings }   what-if on top of the saved settings, not saved
 */
export async function POST(req: Request) {
  try {
    const body = (await req.json()) as { settings?: unknown; reset?: boolean; preview?: unknown };
    if (body.reset) { await saveSettings(null, "plan page"); return NextResponse.json(await getForecast()); }
    if (body.preview !== undefined) return NextResponse.json(await getForecast({ overrides: body.preview }));
    await saveSettings(body.settings ?? {}, "plan page");
    return NextResponse.json(await getForecast());
  } catch (e) {
    if (e instanceof ValidationError) return NextResponse.json({ error: e.message, problems: e.problems }, { status: 400 });
    return NextResponse.json({ error: e instanceof Error ? e.message : String(e) }, { status: 500 });
  }
}
