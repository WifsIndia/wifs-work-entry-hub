import { describe, expect, it } from "vitest";
import { readFileSync } from "node:fs";
import { canEditTarget, daysLeft, duplicateOf, lockedTargetOwner, percent, periodEnd, targetOwnerOptions, type Target } from "@/lib/targets";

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
