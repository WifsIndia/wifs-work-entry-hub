import { z } from "zod";
import type { Database } from "@/integrations/supabase/types";
import { followUpInput, normalizeMobile } from "@/lib/business";

export type AgentLead = Database["public"]["Tables"]["agent_leads"]["Row"];
export const AGENT_LEAD_STATUSES: [string, string][] = [
  ["new", "New"], ["contacted", "Contacted"], ["interested", "Interested"], ["onboarded", "Onboarded"], ["not_interested", "Not interested"],
];
export const agentLeadStatusLabel = (status: string) => AGENT_LEAD_STATUSES.find(([key]) => key === status)?.[1] ?? status;

const text = (max: number) => z.string().trim().max(max).default("");
export const agentLeadInput = z.object({
  id: z.string().uuid().optional(),
  full_name: z.string().trim().min(1, "Enter the full name").max(120),
  mobile: z.string().trim().min(1, "Enter the mobile number").max(40),
  email: text(255), city: text(120), current_occupation: text(200), experience: text(200),
  company_id: z.union([z.literal(""), z.string().uuid()]).default(""),
  lead_source: text(100), notes: text(5000), next_follow_up: followUpInput.default(""),
  status: z.enum(AGENT_LEAD_STATUSES.map(([key]) => key) as [string, ...string[]]).default("new"),
});
export type AgentLeadInput = z.input<typeof agentLeadInput>;

/** Search by name or mobile, combined with the status and company filters. */
export function filterAgentLeads<T extends Pick<AgentLead, "full_name" | "mobile" | "status" | "company_id">>(rows: readonly T[], f: { q: string; status: string; company: string }): T[] {
  const q = f.q.trim().toLowerCase(); const digits = normalizeMobile(f.q);
  return rows.filter((r) => (!q || r.full_name.toLowerCase().includes(q) || r.mobile.toLowerCase().includes(q) || (!!digits && normalizeMobile(r.mobile).includes(digits)))
    && (!f.status || r.status === f.status) && (!f.company || r.company_id === f.company));
}
