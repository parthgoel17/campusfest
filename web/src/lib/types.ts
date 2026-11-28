export type Kpis = {
  as_of: string;
  brands_in_research: number; outreach_attempts: number; brands_contacted: number; brands_replied: number;
  brands_positive_reply: number; brands_inbound: number; brands_meeting_held: number; qualified_brands: number;
  opportunities_created: number; opportunities_reached_proposal: number; open_opportunities: number;
  open_pipeline_value_inr: number; confirmed_partnerships: number; confirmed_cash_partnerships: number;
  confirmed_value_inr: number; confirmed_cash_value_inr: number; confirmed_in_kind_value_inr: number;
  lost_opportunities: number; withdrawn_opportunities: number; target_version: string | null;
  qualified_brands_goal: number | null; confirmed_partnerships_goal: number | null;
  qualified_brands_vs_goal: number | null; confirmed_partnerships_vs_goal: number | null;
  win_rate_closed: number | null; days_to_festival: number;
  cash_collected_inr: number | null; cash_collected_recorded_inr: number; cash_collected_simulated_inr: number;
  cash_collected_note: string;
};

export type FunnelStage = { stage: string; count: number | null; unit: string; conversion_from_previous: number | null; note?: string };

export type Campaign = {
  sponsor_campaign_id: string; campaign_name: string; channel: string; channel_group: "warm" | "cold";
  campaign_owner: string | null; plan_status: string; plan_decision: string | null; plan_rationale: string | null;
  plan_budget_inr: number; outreach_attempts: number; follow_up_attempts: number; brands_touched: number;
  replies: number; positive_replies: number; opt_outs: number; brands_meeting_held: number; qualified_brands: number;
  opportunities: number; open_opportunities: number; confirmed: number; confirmed_cash: number;
  confirmed_cash_value_inr: number; confirmed_value_inr: number; lost_or_withdrawn: number;
  open_pipeline_value_inr: number; reply_rate: number | null; win_rate_closed: number | null;
  opportunity_to_confirmed: number | null;
};

export type PipelineRow = {
  opportunity_id: string; opportunity_name: string; brand_id: string; brand_name: string; industry: string;
  sponsor_campaign_id: string; campaign_name: string; channel: string; channel_group: "warm" | "cold";
  support_type: string; stage: string; proposed_value_inr: number; confirmed_value_inr: number;
  owner_id: string; owner_name: string; stage_since: string; days_in_stage: number; days_to_festival: number;
  brand_qualification: string | null; alert: "on_track" | "at_risk" | "stalled" | "closed"; alert_reasons: string[];
  open_tasks: number; next_task_due: string | null; version_source: string; stage_max_days_won: number | null;
};

export type Unworked = {
  brand_id: string; brand_name: string; industry: string; sponsor_campaign_id: string; campaign_name: string;
  channel: string; channel_group: "warm" | "cold"; brand_owner: string; qualified_at: string;
  days_since_qualified: number; overdue: boolean; open_tasks: number;
};

export type Task = {
  task_id: number; title: string; description: string | null; owner_id: string | null; owner_name?: string | null;
  due_date: string | null; priority: "high" | "medium" | "low"; status: "todo" | "in_progress" | "done" | "cancelled";
  related_type: string | null; related_id: string | null; origin: "manual" | "copilot" | "alert"; evidence: string | null;
  created_at: string; updated_at: string; completed_at: string | null;
};

export type CashSummary = {
  as_of: string; confirmed_cash_deals: number; confirmed_cash_value_inr: number; invoiced_inr: number;
  collected_inr: number; outstanding_inr: number; overdue_inr: number; uninvoiced_confirmed_inr: number;
  deals_without_invoice: number; any_payment_records: boolean; note: string;
  deals: { opportunity_id: string; opportunity_name: string; confirmed_value_inr: number; invoiced_inr: number; collected_inr: number; confirmed_at: string }[];
};

export type TimePoint = {
  as_of: string; qualified_brands: number; qualified_brands_goal: number | null; confirmed_partnerships: number;
  confirmed_partnerships_goal: number | null; confirmed_cash_value_inr: number; open_pipeline_value_inr: number;
  cash_collected_inr: number | null;
};
