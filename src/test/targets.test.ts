import { describe, expect, it } from "vitest";
import { readFileSync } from "node:fs";
import { assignCandidates, assignPool, canDeleteTarget, hasSameTarget, splitRecipients, targetKind, canEditTarget, daysLeft, duplicateOf, lockedTargetOwner, percent, periodEnd, targetOwnerOptions, type Target } from "@/lib/targets";

describe("target periods", () => {
  it("fills the end date from period type and start date", () => {
    expect(periodEnd("2026-04-01", "MONTHLY")).toBe("2026-04-30");
    expect(periodEnd("2026-04-01", "QUARTERLY")).toBe("2026-06-30");
    expect(periodEnd("2026-04-01", "HALF_YEARLY")).toBe("2026-09-30");
    expect(periodEnd("2026-04-01", "YEARLY")).toBe("2027-03-31");
    expect(periodEnd("2026-01-15", "MONTHLY")).toBe("2026-02-14");
  });
  it("counts days left including today, never negative", () => {
    expect(daysLeft("2026-04-30", "2026-04-30")).toBe(1);
    expect(daysLeft("2026-04-30", "2026-04-01")).toBe(30);
    expect(daysLeft("2026-04-30", "2026-05-02")).toBe(0);
  });
  it("percent is achieved over target, none when no target value", () => {
    expect(percent(5, 10)).toBe(50);
    expect(percent(3, null)).toBeNull();
  });
  it("warns only for an active target of the same person, period and scope", () => {
    const base = { id: "a", employee_id: "u", start_date: "2026-04-01", end_date: "2026-04-30", partner_company_id: null, category_id: null, status: "ACTIVE" } as Target;
    const input = { employee_id: "u", start_date: "2026-04-01", end_date: "2026-04-30", partner_company_id: null, category_id: null };
    expect(duplicateOf([base], input)).toBe(base);
    expect(duplicateOf([{ ...base, status: "CLOSED" }], input)).toBeUndefined();
    expect(duplicateOf([{ ...base, category_id: "c" }], input)).toBeUndefined();
    expect(duplicateOf([base], { ...input, id: "a" })).toBeUndefined();
  });
});

describe("personal targets", () => {
  const me = { id: "me", full_name: "Me", role: null, can_set: false };
  const agent = { id: "a1", full_name: "Agent", role: "agent", can_set: true };
  const all = { create: true, edit: true }, none = { create: false, edit: false };
  it("offers New target with Personal Targets create even when there is no team", () => {
    const owners = targetOwnerOptions([me], "me", all, all);
    expect(owners.map((p) => p.id)).toEqual(["me"]);
    expect(lockedTargetOwner(owners, "me")).toBe("me");
  });
  it("hides New target without Personal Targets create and without team members", () => {
    expect(targetOwnerOptions([me], "me", all, none)).toEqual([]);
    expect(targetOwnerOptions([me, agent], "me", none, none)).toEqual([]);
  });
  it("lists self and team together and leaves the owner field open", () => {
    const owners = targetOwnerOptions([agent, me], "me", all, all);
    expect(owners.map((p) => p.id)).toEqual(["a1", "me"]);
    expect(lockedTargetOwner(owners, "me")).toBe("");
    expect(targetOwnerOptions([agent, me], "me", all, none).map((p) => p.id)).toEqual(["a1"]);
    expect(lockedTargetOwner(targetOwnerOptions([agent, me], "me", none, all), "me")).toBe("me");
  });
  it("edits by either rule: team rule, or a target created for oneself", () => {
    const own = { employee_id: "me", set_by: "me" }, given = { employee_id: "me", set_by: "boss" }, team = { employee_id: "a1", set_by: "me" };
    expect(canEditTarget(own, "me", false, none, all)).toBe(true);
    expect(canEditTarget(given, "me", false, all, all)).toBe(false);
    expect(canEditTarget(own, "me", false, all, none)).toBe(false);
    expect(canEditTarget(team, "me", true, all, none)).toBe(true);
    expect(canEditTarget(team, "me", true, none, all)).toBe(false);
  });
  it("keeps the team rule and Company Manager exclusion in the database rules", () => {
    const sql = readFileSync(".lovable/phase9/personal_targets.sql", "utf8");
    expect(sql).toContain("public.wifs_can_set_team_target(auth.uid(), employee_id) AND public.has_permission(auth.uid(), 'targets', 'create')");
    expect(sql).toContain("employee_id = auth.uid() AND set_by = auth.uid()");
    expect(sql).toContain("AND NOT public.has_role(_actor, 'company_manager')");
    expect(sql).toMatch(/base_role IN \('super_admin', 'admin', 'hr', 'manager', 'ado', 'agent', 'employee'\)/);
  });
});

describe("assigning targets to several people", () => {
  const person = (id: string, role: string, company_ids: string[] = []) => ({ id, full_name: id, role, can_set: true, company_ids });
  const pool = [person("ag1", "agent", ["c1"]), person("ag2", "agent", ["c2"]), person("ado1", "ado", ["c1", "c2"]), person("emp1", "employee"), person("mgr1", "manager", ["c1"])];
  const ids = (l: { id: string }[]) => l.map((p) => p.id);
  it("specific users: only the picked people", () => {
    expect(ids(assignCandidates(pool, "users", { role: "", company: "", picked: ["ag2", "emp1"] }))).toEqual(["ag2", "emp1"]);
  });
  it("by role: everyone with that role, optionally within a company", () => {
    expect(ids(assignCandidates(pool, "role", { role: "agent", company: "", picked: [] }))).toEqual(["ag1", "ag2"]);
    expect(ids(assignCandidates(pool, "role", { role: "agent", company: "c2", picked: [] }))).toEqual(["ag2"]);
    expect(assignCandidates(pool, "role", { role: "", company: "", picked: [] })).toEqual([]);
  });
  it("everyone: all eligible people, or only those attached to the chosen company", () => {
    expect(ids(assignCandidates(pool, "all", { role: "", company: "", picked: [] }))).toEqual(["ag1", "ag2", "ado1", "emp1", "mgr1"]);
    expect(ids(assignCandidates(pool, "all", { role: "", company: "c1", picked: [] }))).toEqual(["ag1", "ado1", "mgr1"]);
    expect(ids(assignPool(pool, "c2"))).toEqual(["ag2", "ado1"]);
  });
  it("myself selects nobody from the list", () => {
    expect(assignCandidates(pool, "self", { role: "agent", company: "", picked: ["ag1"] })).toEqual([]);
  });
  it("skips a person who already has a target for the same period and metric", () => {
    const existing = { id: "t", employee_id: "ag1", start_date: "2026-04-01", end_date: "2026-04-30", partner_company_id: null, category_id: null, status: "ACTIVE", target_conversions: 5, target_amount: null } as Target;
    const next = { start_date: "2026-04-01", end_date: "2026-04-30", partner_company_id: null, category_id: null, target_conversions: 8, target_amount: null };
    const r = splitRecipients([existing], [pool[0]!, pool[1]!], next);
    expect(ids(r.create)).toEqual(["ag2"]);
    expect(ids(r.skipped)).toEqual(["ag1"]);
    expect(hasSameTarget([existing], "ag1", { ...next, target_conversions: null, target_amount: 1000 })).toBe(false);
    expect(hasSameTarget([existing], "ag1", { ...next, start_date: "2026-05-01", end_date: "2026-05-31" })).toBe(false);
    expect(hasSameTarget([{ ...existing, status: "CLOSED" }], "ag1", next)).toBe(false);
  });
  it("personal means set for oneself; delete needs Assign Targets delete and a person the user may set targets for", () => {
    expect(targetKind({ employee_id: "me", set_by: "me" })).toBe("PERSONAL");
    expect(targetKind({ employee_id: "me", set_by: "boss" })).toBe("ASSIGNED");
    expect(canDeleteTarget(true, { delete: true })).toBe(true);
    expect(canDeleteTarget(true, { delete: false })).toBe(false);
    expect(canDeleteTarget(false, { delete: true })).toBe(false);
  });
  it("seeds the matrix defaults and keeps the team rule for delete and the people list", () => {
    const sql = readFileSync(".lovable/phase10/target_assignment.sql", "utf8");
    expect(sql).toContain("true, true, true, r.base_role IN ('super_admin', 'admin'), r.base_role = 'super_admin'");
    expect(sql).toMatch(/base_role IN \('super_admin', 'admin', 'manager', 'ado'\)/);
    expect(sql).toContain("public.wifs_can_set_team_target(auth.uid(), employee_id)\n         AND public.has_permission(auth.uid(), 'target_assignment', 'delete')");
    expect(sql).toContain("IF public.has_role(_uid, 'company_manager') THEN RETURN; END IF;");
  });
});
