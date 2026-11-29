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
  /** Cash received BEFORE THE FESTIVAL (the objective); null when no receipts are visible at the snapshot. */
  cash_collected_inr: number | null;
  cash_collected_before_festival_recorded_inr: number; cash_collected_before_festival_simulated_inr: number;
  cash_collected_after_festival_inr: number; cash_collected_total_inr: number | null;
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
  related_type: string | null; related_id: string | null; origin: "manual" | "copilot" | "alert" | "example"; evidence: string | null;
  created_at: string; updated_at: string; completed_at: string | null;
};

export type CashSummary = {
  as_of: string; festival_starts_at: string; confirmed_cash_deals: number; confirmed_cash_value_inr: number; invoiced_inr: number;
  collected_before_festival_inr: number; collected_before_festival_recorded_inr: number; collected_before_festival_simulated_inr: number;
  collected_after_festival_inr: number; collected_total_inr: number;
  outstanding_inr: number; overdue_inr: number; uninvoiced_confirmed_inr: number;
  deals_without_invoice: number; any_payment_records: boolean; note: string;
  receipts_on_unconfirmed_deals: { opportunity_id: string; opportunity_name: string; stage: string; received_inr: number }[];
  deals: { opportunity_id: string; opportunity_name: string; confirmed_value_inr: number; invoiced_inr: number;
           collected_before_festival_inr: number; collected_total_inr: number; confirmed_at: string }[];
  collection_timing: {
    invoices: number; paid_in_full: number; open: number;
    median_confirm_to_invoice_days: number | null; median_invoice_to_payment_days_paid_only: number | null;
    median_days_to_pay_counting_open: number | null; median_open_invoice_age_days: number | null; oldest_open_invoice_age_days: number | null;
    with_promised_pay_date: number; share_with_promised_pay_date: number | null; missed_promises: number; note: string;
    mature_invoices_27d: number; paid_within_27d: number; share_paid_within_27d: number | null;
  };
};

export type Resources = {
  approved_budget_inr: number; planned_inr: number; committed_inr: number; spent_inr: number;
  unallocated_inr: number; available_inr: number; hours_available_per_week: number; hours_allocated_per_week: number; note: string;
  lines: { line_id: number; category: string; strategy_id: string | null; strategy_name: string | null; planned_inr: number;
           committed_inr: number; spent_inr: number; note: string | null; source: string }[];
  by_strategy: { strategy_id: string; name: string; planned_inr: number; committed_inr: number; spent_inr: number; hours_per_week: number }[];
  team: { owner_id: string; owner_name: string; role: string | null; hours_per_week: number; source: string; allocated: number; over_allocated: boolean }[];
  allocations: { owner_id: string; owner_name: string; strategy_id: string; hours_per_week: number }[];
};

export type TimePoint = {
  as_of: string; qualified_brands: number; qualified_brands_goal: number | null; confirmed_partnerships: number;
  confirmed_partnerships_goal: number | null; confirmed_cash_value_inr: number; open_pipeline_value_inr: number;
  cash_collected_inr: number | null;
};
