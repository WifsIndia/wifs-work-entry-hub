import { supabase } from "@/integrations/supabase/client";
import type { Database } from "@/integrations/supabase/types";

export type Target = Database["public"]["Tables"]["sales_targets"]["Row"];
export type TargetPerson = { id: string; full_name: string; role: string | null; can_set: boolean };
export type TargetProgress = { conversions: number; amount: number };
export const PERIODS = ["MONTHLY", "QUARTERLY", "HALF_YEARLY", "YEARLY"] as const;
export type Period = (typeof PERIODS)[number];
export const PERIOD_LABELS: Record<Period, string> = { MONTHLY: "Monthly", QUARTERLY: "Quarterly", HALF_YEARLY: "Half-yearly", YEARLY: "Yearly" };
const MONTHS: Record<Period, number> = { MONTHLY: 1, QUARTERLY: 3, HALF_YEARLY: 6, YEARLY: 12 };

/** Last day of the period that starts on `start` (YYYY-MM-DD): start + N months − 1 day. */
export function periodEnd(start: string, period: Period): string {
  const [y = 0, m = 1, d = 1] = start.split("-").map(Number);
  const months = (m - 1) + MONTHS[period];
  const ty = y + Math.floor(months / 12), tm = months % 12;
  const lastOfTarget = new Date(Date.UTC(ty, tm + 1, 0)).getUTCDate();
  const next = new Date(Date.UTC(ty, tm, Math.min(d, lastOfTarget)));
  next.setUTCDate(next.getUTCDate() - 1);
  return next.toISOString().slice(0, 10);
}

/** Days left including today; 0 once the period has ended. */
export function daysLeft(end: string, today: string): number {
  const diff = Math.round((Date.parse(`${end}T00:00:00Z`) - Date.parse(`${today}T00:00:00Z`)) / 86400000) + 1;
  return Math.max(diff, 0);
}

export const percent = (achieved: number, target: number | null | undefined) =>
  target && target > 0 ? Math.round((achieved / target) * 100) : null;

/** Same person, same dates and same company/category scope, still active. */
export function duplicateOf(targets: Target[], t: { id?: string; employee_id: string; start_date: string; end_date: string; partner_company_id: string | null; category_id: string | null }) {
  return targets.find((x) => x.id !== t.id && x.status === "ACTIVE" && x.employee_id === t.employee_id
    && x.start_date === t.start_date && x.end_date === t.end_date
    && (x.partner_company_id ?? null) === (t.partner_company_id ?? null) && (x.category_id ?? null) === (t.category_id ?? null));
}

export type TargetRights = { create: boolean; edit: boolean };

/** People the signed-in user may pick as the owner of a new target: themselves with Personal Targets create, team members with Targets create. */
export function targetOwnerOptions(people: TargetPerson[], uid: string, team: TargetRights, personal: TargetRights): TargetPerson[] {
  return people.filter((p) => (team.create && p.can_set) || (p.id === uid && personal.create));
}

/** The user's own id when they are the only possible owner (no eligible team members), so the field is preselected and locked. */
export function lockedTargetOwner(options: TargetPerson[], uid: string): string {
  return options.length === 1 && options[0]?.id === uid ? uid : "";
}

/** Edit by the team rule, or a target the user created for themselves with Personal Targets edit. */
export function canEditTarget(t: Pick<Target, "employee_id" | "set_by">, uid: string, canSetOwner: boolean, team: TargetRights, personal: TargetRights): boolean {
  return (team.edit && canSetOwner) || (personal.edit && !!uid && t.employee_id === uid && t.set_by === uid);
}

/** A target someone set for themselves is Personal; one set by somebody else is Assigned. */
export type TargetKind = "PERSONAL" | "ASSIGNED";
export const targetKind = (t: Pick<Target, "employee_id" | "set_by">): TargetKind => (t.set_by === t.employee_id ? "PERSONAL" : "ASSIGNED");

/** Delete needs Assign Targets > Delete and a person the user may set targets for. */
export const canDeleteTarget = (canSetOwner: boolean, assignment: { delete: boolean }) => assignment.delete && canSetOwner;

export const ASSIGN_ROLES = ["agent", "ado", "employee", "manager"] as const;
export const TARGET_ROLE_LABELS: Record<string, string> = { manager: "WIFS Manager", ado: "ADO", agent: "Agent", employee: "Employee" };
export type AssignMode = "self" | "users" | "role" | "all";
/** An active person the signed-in user may set a target for, with the companies they are attached to. */
export type Assignee = TargetPerson & { company_ids: string[] };

/** People offered for assignment: everyone eligible, or only those attached to the chosen company. */
export function assignPool(pool: Assignee[], company: string): Assignee[] {
  return company ? pool.filter((p) => p.company_ids.includes(company)) : pool;
}

/** People an "Assign to" choice selects, before any are unticked in the preview. */
export function assignCandidates(pool: Assignee[], mode: AssignMode, o: { role: string; company: string; picked: string[] }): Assignee[] {
  const list = assignPool(pool, o.company);
  if (mode === "users") return list.filter((p) => o.picked.includes(p.id));
  if (mode === "role") return o.role ? list.filter((p) => p.role === o.role) : [];
  return mode === "all" ? list : [];
}

type NewTarget = Pick<Target, "start_date" | "end_date" | "partner_company_id" | "category_id" | "target_conversions" | "target_amount">;
/** The person already has an active target for the same period and scope measuring the same thing (conversions or amount). */
export function hasSameTarget(targets: Target[], employeeId: string, t: NewTarget): boolean {
  return targets.some((x) => x.status === "ACTIVE" && x.employee_id === employeeId
    && x.start_date === t.start_date && x.end_date === t.end_date
    && (x.partner_company_id ?? null) === (t.partner_company_id ?? null) && (x.category_id ?? null) === (t.category_id ?? null)
    && ((Number(t.target_conversions) > 0 && Number(x.target_conversions) > 0) || (Number(t.target_amount) > 0 && Number(x.target_amount) > 0)));
}

/** One target per person: those who already have the same target are skipped. */
export function splitRecipients<P extends { id: string }>(targets: Target[], recipients: P[], t: NewTarget): { create: P[]; skipped: P[] } {
  const create: P[] = [], skipped: P[] = [];
  for (const p of recipients) (hasSameTarget(targets, p.id, t) ? skipped : create).push(p);
  return { create, skipped };
}

export async function loadTargets() {
  const [t, p, people, assignable] = await Promise.all([
    supabase.from("sales_targets").select("*").order("start_date", { ascending: false }),
    supabase.rpc("wifs_target_progress"),
    supabase.rpc("wifs_target_people"),
    supabase.rpc("wifs_target_assignees"),
  ]);
  if (t.error) throw t.error;
  if (p.error) throw p.error;
  if (people.error) throw people.error;
  if (assignable.error) throw assignable.error;
  const progress: Record<string, TargetProgress> = {};
  for (const r of p.data ?? []) progress[r.target_id] = { conversions: Number(r.achieved_conversions), amount: Number(r.achieved_amount) };
  const list = (people.data ?? []) as TargetPerson[];
  const byId = new Map(list.map((x) => [x.id, x]));
  const assignees: Assignee[] = (assignable.data ?? []).flatMap((a) => {
    const person = byId.get(a.id);
    return person ? [{ ...person, company_ids: a.company_ids ?? [] }] : [];
  });
  return { targets: (t.data ?? []) as Target[], progress, people: list, assignees };
}
