import { readFn } from "@/lib/db";
import { resolveAsOf, type SearchParams } from "@/lib/asof";
import { pct, rupees } from "@/lib/format";
import type { Campaign } from "@/lib/types";
import { ChannelTag, PageHeader } from "@/components/bits";
import { CampaignPlanDialog, NewCampaignDialog } from "@/components/forms";
import { team as getTeam } from "@/lib/db";

type FollowUp = { sponsor_campaign_id: string; attempt_no: number; attempts: number; reply_rate: number; positive_rate: number; meeting_rate: number };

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
        intro="Acquisition results by campaign at this date. Outreach counts use each interaction's campaign; qualified brands use the brand's latest qualification source; deals use the campaign recorded when the deal was opened. Results show association, not proof that a channel caused a deal."
        actions={<NewCampaignDialog team={team} asOf={asOf} />}
      />
      <div className="panel mb-5 overflow-x-auto">
        <table className="data">
          <thead>
            <tr>
              <th>Campaign</th><th className="num">Attempts</th><th className="num">Reply rate</th><th className="num">Qualified</th>
              <th className="num">Deals</th><th className="num">Confirmed</th><th className="num">Cash confirmed</th><th className="num">Open pipeline</th>
              <th>What the data says</th><th>Decision</th><th></th>
            </tr>
          </thead>
          <tbody>
            {rows.map((c) => {
              const e = evidence(c);
              return (
                <tr key={c.sponsor_campaign_id}>
                  <td className="min-w-44"><div className="font-medium">{c.campaign_name}</div><div className="text-xs text-muted">{c.campaign_owner} <ChannelTag group={c.channel_group} /></div></td>
                  <td className="num">{c.outreach_attempts}{c.follow_up_attempts > 0 && <div className="text-xs text-muted">{c.follow_up_attempts} follow-ups</div>}</td>
                  <td className="num">{pct(c.reply_rate)}</td>
                  <td className="num">{c.qualified_brands}</td>
                  <td className="num">{c.opportunities}</td>
                  <td className="num">{c.confirmed}</td>
                  <td className="num font-semibold">{rupees(c.confirmed_cash_value_inr, { compact: true })}</td>
                  <td className="num">{rupees(c.open_pipeline_value_inr, { compact: true })}</td>
                  <td className={`max-w-72 text-sm ${e.tone === "bad" ? "text-brick" : e.tone === "good" ? "text-teal" : "text-muted"}`}>{e.text}</td>
                  <td className="max-w-56 text-sm">
                    {c.plan_decision ? <><span className="font-semibold capitalize">{c.plan_decision}</span>{c.plan_status !== "active" && <span className="text-muted">, {c.plan_status}</span>}<div className="text-xs text-muted">{c.plan_rationale}</div></> : <span className="text-muted">Not decided</span>}
                    {c.plan_budget_inr > 0 && <div className="text-xs text-muted">Budget {rupees(c.plan_budget_inr)}</div>}
                  </td>
                  <td><CampaignPlanDialog c={c} /></td>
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
