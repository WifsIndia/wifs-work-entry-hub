import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const sql = readFileSync(".lovable/phase6/task_self_assignment.sql", "utf8");
const flat = sql.replace(/\s+/g, " ");

function policySql(name: string) {
  const start = sql.indexOf(`ALTER POLICY "${name}"`);
  const end = sql.indexOf(";", start);
  return start < 0 ? "" : sql.slice(start, end).replace(/\s+/g, " ");
}

describe("self-assigned task database rules", () => {
  it("allows every role with Tasks > Create to create a task only for themselves through the new path", () => {
    const create = policySql("managers create tasks");
    expect(create).toContain("OR (has_permission(auth.uid(), 'tasks'::text, 'create'::text) AND created_by = auth.uid() AND assignee_id = auth.uid())");
    expect(create).toContain("is_admin(auth.uid()) OR (has_role(auth.uid(), 'manager'::app_role) AND is_manager_of(auth.uid(), assignee_id))");
    expect(create).toContain("wifs_task_support_can_assign(assignee_id)");
  });

  it("requires Tasks > Edit and keeps both the creator and assignee as the signed-in user", () => {
    const manage = policySql("managers manage tasks");
    const selfRule = "OR (has_permission(auth.uid(), 'tasks'::text, 'edit'::text) AND created_by = auth.uid() AND assignee_id = auth.uid())";
    expect(manage.split(selfRule)).toHaveLength(3);
    expect(flat).toContain("old.created_by = auth.uid() and old.assignee_id = auth.uid() and new.assignee_id = auth.uid() and public.has_permission(auth.uid(), 'tasks', 'edit')");
  });

  it("keeps extra assignees on a self task inside the creator's existing reporting or support scope", () => {
    const start = sql.indexOf("CREATE OR REPLACE FUNCTION public.wifs_task_coassignee_allowed");
    const body = sql.slice(start).replace(/\s+/g, " ");
    expect(body).toContain("_user = (SELECT auth.uid()) OR t.created_by <> (SELECT auth.uid()) OR t.assignee_id <> (SELECT auth.uid()) OR public.is_manager_of((SELECT auth.uid()), _user) OR public.wifs_task_support_can_assign(_user)");
  });

  it("does not widen deletion or change reporting and support relationships", () => {
    expect(sql).not.toMatch(/managers delete tasks|CREATE TABLE|DROP |INSERT INTO|UPDATE public\.|employee_managers|support_assignments|company_manager_companies/i);
  });
});
