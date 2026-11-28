import { NextResponse } from "next/server";
import { GoogleGenAI, type Content, type Part } from "@google/genai";
import { defaultAsOf } from "@/lib/db";
import { systemPrompt } from "@/lib/copilot/prompt";
import { executeTool, TOOL_DECLARATIONS, type Proposal } from "@/lib/copilot/tools";

export const runtime = "nodejs";
export const maxDuration = 60;

const MODELS = (process.env.GEMINI_MODEL ? [process.env.GEMINI_MODEL] : [])
  .concat(["gemini-3.6-flash", "gemini-3.5-flash", "gemini-2.5-flash"])
  .filter((m, i, a) => a.indexOf(m) === i);
let workingModel: string | null = null;

type TraceItem = { tool: string; args: Record<string, unknown>; ok: boolean; summary?: string };

function trimHistory(h: Content[], max = 40): Content[] {
  if (h.length <= max) return h;
  let start = h.length - max;
  // never start in the middle of a function call / response pair: start at a user text turn
  while (start < h.length && !(h[start].role === "user" && h[start].parts?.some((p) => typeof p.text === "string"))) start++;
  return h.slice(start);
}

function summarize(result: Record<string, unknown>): string | undefined {
  if ("error" in result) return String(result.error);
  if ("row_count" in result) return `${result.row_count} rows`;
  if ("total_matching" in result) return `${result.total_matching} deals`;
  if ("count" in result) return `${result.count} rows`;
  if ("result" in result && typeof result.result === "number") return `= ${result.result}`;
  return undefined;
}

export async function POST(req: Request) {
  const key = process.env.GEMINI_API_KEY;
  if (!key) {
    return NextResponse.json({ error: "The copilot is not configured: set GEMINI_API_KEY in the environment." }, { status: 503 });
  }
  const body = (await req.json()) as { history?: Content[]; message: string; asOf?: string | null };
  if (!body.message?.trim()) return NextResponse.json({ error: "Empty message" }, { status: 400 });
  const asOf = body.asOf && /^\d{4}-\d{2}-\d{2}$/.test(body.asOf) ? body.asOf : await defaultAsOf();

  const ai = new GoogleGenAI({ apiKey: key });
  const system = await systemPrompt(asOf);
  const contents: Content[] = [...trimHistory(body.history ?? []), { role: "user", parts: [{ text: body.message }] }];
  const trace: TraceItem[] = [];
  const proposals: Proposal[] = [];
  let reply = "";

  const generate = async () => {
    const order = workingModel ? [workingModel, ...MODELS.filter((m) => m !== workingModel)] : MODELS;
    let lastErr: unknown;
    for (const model of order) {
      try {
        const r = await ai.models.generateContent({
          model, contents,
          config: { systemInstruction: system, tools: [{ functionDeclarations: TOOL_DECLARATIONS as never }], temperature: 0.2 },
        });
        workingModel = model;
        return { r, model };
      } catch (e) {
        lastErr = e;
        const msg = e instanceof Error ? e.message : String(e);
        if (!/404|not found|NOT_FOUND|429|RESOURCE_EXHAUSTED|503|UNAVAILABLE/i.test(msg)) throw e;
      }
    }
    throw lastErr;
  };

  try {
    let model = "";
    for (let step = 0; step < 10; step++) {
      const { r, model: m } = await generate();
      model = m;
      const content = r.candidates?.[0]?.content;
      if (!content) { reply = "The model returned no answer. Try rephrasing the question."; break; }
      contents.push(content);
      const calls = r.functionCalls ?? [];
      if (calls.length === 0) { reply = r.text ?? ""; break; }
      const parts: Part[] = [];
      for (const call of calls) {
        const args = (call.args ?? {}) as Record<string, unknown>;
        let result: Record<string, unknown>;
        try { result = await executeTool(call.name ?? "", args, { asOf, proposals }); }
        catch (e) { result = { error: e instanceof Error ? e.message : String(e) }; }
        trace.push({ tool: call.name ?? "", args, ok: !("error" in result), summary: summarize(result) });
        parts.push({ functionResponse: { id: call.id, name: call.name, response: { result } } });
      }
      contents.push({ role: "user", parts });
      if (step === 9) reply = "I stopped after 10 tool steps. Ask a narrower question or continue.";
    }
    return NextResponse.json({ reply, trace, proposals, history: contents, model, asOf });
  } catch (e) {
    const msg = e instanceof Error ? e.message : String(e);
    return NextResponse.json({ error: `Copilot request failed: ${msg.slice(0, 400)}` }, { status: 502 });
  }
}
