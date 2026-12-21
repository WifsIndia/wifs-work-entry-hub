import { createServerFn } from "@tanstack/react-start";
import { requireSupabaseAuth } from "@/integrations/supabase/auth-middleware";
import type { CompanyScope } from "./business";
import { agentLeadInput, type AgentLead } from "./agent-leads";

// Row access is decided by the database (Agent Leads permissions and row rules); this only loads and saves.
export const getAgentLeads = createServerFn({ method: "POST" }).middleware([requireSupabaseAuth]).handler(async ({ context }) => {
  const db = context.supabase;
  const rows: AgentLead[] = [];
  for (let from = 0; ; from += 500) {
    const page = await db.from("agent_leads").select("*").order("created_at", { ascending: false }).order("id").range(from, from + 499);
    if (page.error) throw new Error(page.error.message);
    rows.push(...page.data);
    if (page.data.length < 500) break;
  }
  const [companies, sources, admin, attached] = await Promise.all([
    db.from("companies").select("id, name, active").eq("kind", "partner").order("name"),
    db.from("lead_sources").select("code, label, active").order("sort_order").order("label"),
    db.rpc("is_admin", { _user_id: context.userId }),
    db.from("user_companies").select("company_id").eq("user_id", context.userId),
  ]);
  for (const r of [companies, admin, attached]) if (r.error) throw new Error(r.error.message);
  // Same rule as the lead form: Admin and Super Admin choose from every company, others only from attached ones.
  const companyScope: CompanyScope = { all: !!admin.data, ids: (attached.data ?? []).map((x) => x.company_id) };
  return { rows, companies: companies.data ?? [], sources: sources.data ?? [], companyScope };
});

export const saveAgentLead = createServerFn({ method: "POST" }).middleware([requireSupabaseAuth]).inputValidator((d) => agentLeadInput.parse(d)).handler(async ({ data, context }) => {
  const { id, ...f } = data;
  const row = { full_name: f.full_name, mobile: f.mobile, email: f.email || null, city: f.city || null, current_occupation: f.current_occupation || null,
    experience: f.experience || null, company_id: f.company_id || null, lead_source: f.lead_source || null, notes: f.notes || null,
    next_follow_up: f.next_follow_up || null, status: f.status };
  const r = id
    ? await context.supabase.from("agent_leads").update(row).eq("id", id).select("id")
    : await context.supabase.from("agent_leads").insert(row).select("id");
  if (r.error || !r.data?.length) throw new Error("Could not save. Check your permissions and the entered details, then try again.");
  return r.data[0]?.id ?? "";
});
