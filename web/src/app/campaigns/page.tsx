import { readFn } from "@/lib/db";
import { resolveAsOf, type SearchParams } from "@/lib/asof";
import { pct, rupees } from "@/lib/format";
import type { Campaign } from "@/lib/types";
import { ChannelTag, PageHeader } from "@/components/bits";
import { CampaignPlanDialog, NewCampaignDialog } from "@/components/forms";
import { team as getTeam } from "@/lib/db";

type FollowUp = { sponsor_campaign_id: string; attempt_no: number; attempts: number; reply_rate: number; positive_rate: number; meeting_rate: number };

const VERDICT = {
  scale: { label: "Scale", cls: "bg-teal-soft text-teal" },
  stop: { label: "Stop or fix", cls: "bg-brick-soft text-brick" },
  early: { label: "Too early", cls: "bg-surface text-muted" },
  watch: { label: "Watch", cls: "bg-surface text-ink" },
  idle: { label: "No activity", cls: "bg-surface text-muted" },
} as const;

/** What the evidence suggests, in a chip and a few words; the full reasoning sits behind "Why". The decision stays with the team. */
function verdict(c: Campaign): { v: keyof typeof VERDICT; short: string } {
  const closed = c.confirmed + c.lost_or_withdrawn;
  if (c.outreach_attempts === 0) return { v: "idle", short: "Nothing sent yet" };
  if (c.confirmed_cash === 0 && c.opportunities >= 3) return { v: "stop", short: `${c.opportunities} deals, no cash won` };
  if (closed >= 3 && c.win_rate_closed !== null && c.win_rate_closed >= 0.8) return { v: "scale", short: `Won ${c.confirmed} of ${closed} closed deals` };
  if (closed < 3 && c.open_opportunities > 0) return { v: "early", short: closed === 0 ? "No deals closed yet" : `Only ${closed} ${closed === 1 ? "deal" : "deals"} closed so far` };
  return { v: "watch", short: `${c.confirmed} of ${c.opportunities} deals won` };
}

/** Evidence statement only; the decision stays with the team. */
function evidence(c: Campaign): { text: string; tone: "good" | "bad" | "neutral" } {
  if (c.outreach_attempts === 0) return { text: "No activity yet.", tone: "neutral" };
  if (c.confirmed_cash === 0 && c.opportunities >= 3)
    return { text: `${c.outreach_attempts} attempts and ${c.opportunities} deals, but no confirmed cash. ${rupees(c.open_pipeline_value_inr, { compact: true })} still open.`, tone: "bad" };
  const closed = c.confirmed + c.lost_or_withdrawn;
  if (closed >= 3 && c.win_rate_closed !== null && c.win_rate_closed >= 0.8)
    return { text: `${c.confirmed} of ${closed} closed deals won. Closing is strong among completed deals; check how many qualified brands never got a deal, and acquisition volume, before scaling.`, tone: "good" };
  if (closed < 3 && c.open_opportunities > 0)
    return { text: `Too few closed deals to judge: ${c.confirmed} won, ${c.lost_or_withdrawn} lost, ${c.open_opportunities} still open.`, tone: "neutral" };
  return { text: `${c.confirmed} confirmed from ${c.opportunities} deals.`, tone: "neutral" };
}

export default async function Campaigns({ searchParams }: { searchParams: SearchParams }) {
  const asOf = await resolveAsOf(searchParams);
  const [rows, fu, team] = await Promise.all([
    readFn<Campaign[]>("campaign_performance", asOf),
    readFn<FollowUp[]>("follow_up_effect", asOf),
    getTeam(),
  ]);
  const followUps = fu.filter((f) => f.attempt_no > 1);
  const followUpSends = followUps.reduce((s, f) => s + f.attempts, 0);
  const followUpReplies = followUps.reduce((s, f) => s + Math.round(f.reply_rate * f.attempts), 0);

  return (
    <>
      <PageHeader
        title="Campaigns"
        intro="How each outreach campaign is doing at this date, and what the evidence suggests. Results show association, not proof that a campaign caused a deal."
        actions={<NewCampaignDialog team={team} asOf={asOf} />}
      />
      <div className="panel mb-5 overflow-x-auto">
        <table className="data">
          <thead>
            <tr>
              <th>Campaign</th><th className="num">Messages</th><th className="num">Reply rate</th>
              <th className="num">Deals</th><th className="num">Won</th><th className="num">Cash won</th><th className="num">Still open</th>
              <th>The data suggests</th><th>Team decision</th>
            </tr>
          </thead>
          <tbody>
            {rows.map((c) => {
              const e = evidence(c);
              const v = verdict(c);
              return (
                <tr key={c.sponsor_campaign_id}>
                  <td className="min-w-44"><div className="font-medium">{c.campaign_name}</div><div className="text-xs text-muted">{c.campaign_owner} <ChannelTag group={c.channel_group} /></div></td>
                  <td className="num">{c.outreach_attempts}{c.follow_up_attempts > 0 && <div className="text-xs text-muted">{c.follow_up_attempts} follow-ups</div>}</td>
                  <td className="num">{pct(c.reply_rate)}</td>
                  <td className="num">{c.opportunities}</td>
                  <td className="num">{c.confirmed}</td>
                  <td className="num font-semibold">{rupees(c.confirmed_cash_value_inr, { compact: true })}</td>
                  <td className="num">{rupees(c.open_pipeline_value_inr, { compact: true })}</td>
                  <td className="max-w-64 text-sm">
                    <span className={`rounded-full px-2 py-0.5 text-xs font-semibold ${VERDICT[v.v].cls}`}>{VERDICT[v.v].label}</span>
                    <div className="mt-1">{v.short}</div>
                    <details className="mt-0.5 text-xs text-muted"><summary className="cursor-pointer">Why</summary>{e.text}</details>
                  </td>
                  <td className="max-w-56 text-sm">
                    {c.plan_decision ? <><span className="font-semibold capitalize">{c.plan_decision}</span>{c.plan_status !== "active" && <span className="text-muted">, {c.plan_status}</span>}<div className="line-clamp-2 text-xs text-muted">{c.plan_rationale}</div></> : <span className="text-muted">Not decided</span>}
                    {c.plan_budget_inr > 0 && <div className="text-xs text-muted">Budget {rupees(c.plan_budget_inr)}</div>}
                    <div className="mt-1"><CampaignPlanDialog c={c} /></div>
                  </td>
                </tr>
              );
            })}
          </tbody>
        </table>
      </div>

      <section className="panel p-5" aria-labelledby="fu-h">
        <h2 id="fu-h">Do follow-up messages work?</h2>
        <p className="mb-3 text-sm text-muted">
          {followUpSends === 0
            ? "No repeat messages at this date."
            : followUpReplies === 0
              ? `${followUpSends} repeat messages to the same contact produced no replies; every reply at this date came from a first message.`
              : `${followUpSends} repeat messages to the same contact produced ${followUpReplies} replies (${Math.round((100 * followUpReplies) / followUpSends)}%). Compare with first-message reply rates below.`}
        </p>
        <table className="data max-w-3xl">
          <thead><tr><th>Campaign</th><th className="num">Message</th><th className="num">Sent</th><th className="num">Replied</th><th className="num">Positive</th><th className="num">Meeting held</th></tr></thead>
          <tbody>
            {fu.filter((f) => rows.find((r) => r.sponsor_campaign_id === f.sponsor_campaign_id)?.channel_group === "cold").map((f) => (
              <tr key={`${f.sponsor_campaign_id}-${f.attempt_no}`}>
                <td>{rows.find((r) => r.sponsor_campaign_id === f.sponsor_campaign_id)?.campaign_name}</td>
                <td className="num">{["First", "Second", "Third", "Fourth", "Fifth"][f.attempt_no - 1] ?? `#${f.attempt_no}`}</td>
                <td className="num">{f.attempts}</td>
                <td className="num">{pct(f.reply_rate)}</td>
                <td className="num">{pct(f.positive_rate)}</td>
                <td className="num">{pct(f.meeting_rate)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </section>
    </>
  );
}
