import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { assignableOptions, canOpenTaskEditor, taskManageAccess, withSelfOption, withSupportNames, type TaskSupportPerson } from "@/lib/task-support-scope";

const sql = readFileSync(".lovable/phase4/task_support_permissions.sql", "utf8");
const flat = sql.replace(/\s+/g, " ");

function functionSql(name: string) {
  const start = sql.indexOf(`CREATE OR REPLACE FUNCTION public.${name}(`);
  const end = sql.indexOf("\n$$;", start);
  return start < 0 || end < 0 ? "" : sql.slice(start, end).replace(/\s+/g, " ");
}
function policySql(name: string) {
  const start = sql.indexOf(`ALTER POLICY "${name}"`);
  const end = sql.indexOf(";", start);
  return start < 0 ? "" : sql.slice(start, end).replace(/\s+/g, " ");
}

describe("support-based task rules in the database", () => {
  it("adds no table, deletes nothing and leaves support and reporting data untouched", () => {
    for (const forbidden of [/CREATE TABLE/i, /DROP /i, /\bDELETE FROM\b/i, /\bINSERT INTO\b/i, /\bUPDATE public\./i, /ALTER TABLE/i, /company_manager_companies/i])
      expect(sql).not.toMatch(forbidden);
    // Only task policies are altered.
    expect([...sql.matchAll(/ALTER POLICY "[^"]+" ON public\.(\w+)/g)].map((m) => m[1]).sort()).toEqual(["task_assignees", "tasks", "tasks", "tasks"]);
  });

  it("scopes assigning to the signed-in user's own active support relationships", () => {
    const body = functionSql("wifs_task_support_can_assign");
    expect(body).toContain("SECURITY DEFINER");
    expect(body).toContain("SET search_path TO 'public'");
    // No caller-supplied actor: nobody can ask on behalf of someone else.
    expect(sql).toContain("FUNCTION public.wifs_task_support_can_assign(_target uuid)");
    expect(body).toContain("_target <> (SELECT auth.uid())");
    // Rule A: WIFS Manager or Company Manager helping an ADO → that ADO's other active helpers.
    expect(body).toContain("public.has_role((SELECT auth.uid()), 'manager') OR public.has_role((SELECT auth.uid()), 'company_manager')");
    expect(body).toContain("mine.helper_id = (SELECT auth.uid()) AND mine.end_date IS NULL AND theirs.helper_id = _target AND public.has_role(mine.subject_id, 'ado')");
    expect(body).toContain("theirs.subject_id = mine.subject_id AND theirs.end_date IS NULL");
    // Rule B: Company Manager → own active helpers.
    expect(body).toContain("sa.subject_id = (SELECT auth.uid()) AND sa.helper_id = _target AND sa.end_date IS NULL");
    // Every support lookup is limited to active rows, and never follows reporting links.
    expect(body.match(/support_assignments/g)).toHaveLength(3);
    expect(body.match(/end_date IS NULL/g)).toHaveLength(3);
    expect(body).not.toMatch(/employee_managers|manager_id|is_in_hierarchy|is_manager_of/);
  });

  it("lets a helper see only tasks assigned to a subject they actively support", () => {
    const body = functionSql("wifs_task_support_can_view");
    expect(body).toContain("sa.helper_id = (SELECT auth.uid()) AND sa.end_date IS NULL");
    expect(body).toContain("sa.subject_id = _assignee OR EXISTS (SELECT 1 FROM public.task_assignees ta WHERE ta.task_id = _task AND ta.user_id = sa.subject_id)");
  });

  it("keeps every existing task rule and only adds support branches behind the role's Tasks permission", () => {
    const view = policySql("view permitted tasks");
    expect(view).toContain("is_super_admin(auth.uid()) OR (assignee_id = auth.uid()) OR (created_by = auth.uid()) OR is_task_assignee(id, auth.uid())");
    expect(view).toContain("can_view_employee(auth.uid(), assignee_id) AND in_company_scope(auth.uid(), assignee_id)");
    expect(view).toContain("OR (has_permission(auth.uid(), 'tasks'::text, 'view'::text) AND wifs_task_support_can_view(id, assignee_id))");

    const create = policySql("managers create tasks");
    expect(create).toContain("(is_admin(auth.uid()) OR (has_role(auth.uid(), 'manager'::app_role) AND is_manager_of(auth.uid(), assignee_id)))");
    expect(create).toContain("OR (has_permission(auth.uid(), 'tasks'::text, 'create'::text) AND in_company_scope(auth.uid(), assignee_id) AND (created_by = auth.uid()) AND wifs_task_support_can_assign(assignee_id))");

    const manage = policySql("managers manage tasks");
    const supportEdit = "OR (has_permission(auth.uid(), 'tasks'::text, 'edit'::text) AND in_company_scope(auth.uid(), assignee_id) AND (created_by = auth.uid()) AND wifs_task_support_can_assign(assignee_id))";
    // Both the row being edited and the saved result must stay inside the support scope.
    expect(manage.split(supportEdit)).toHaveLength(3);
    expect(manage.match(/\(is_admin\(auth\.uid\(\)\) OR is_manager_of\(auth\.uid\(\), assignee_id\)\)/g)).toHaveLength(2);

    // Deleting tasks is not widened.
    expect(sql).not.toContain('"managers delete tasks"');
  });

  it("limits co-assignees on support-scoped tasks without changing earlier cases", () => {
    expect(policySql("managers add task assignees")).toContain(
      "can_manage_task(task_id) AND (is_super_admin(auth.uid()) OR in_company_scope(auth.uid(), user_id)) AND wifs_task_coassignee_allowed(task_id, user_id)");
    const body = functionSql("wifs_task_coassignee_allowed");
    expect(body).toContain("public.is_manager_of((SELECT auth.uid()), t.assignee_id) OR NOT public.wifs_task_support_can_assign(t.assignee_id) OR public.is_manager_of((SELECT auth.uid()), _user) OR public.wifs_task_support_can_assign(_user)");
  });

  it("keeps the update guard and lets through only a support-scoped creator with edit permission", () => {
    expect(flat).toContain("if public.is_admin(auth.uid()) or public.is_manager_of(auth.uid(), old.assignee_id) or (old.created_by = auth.uid() and public.has_permission(auth.uid(), 'tasks', 'edit') and public.wifs_task_support_can_assign(old.assignee_id)) then return new;");
    expect(flat).toContain("new.assignee_id := old.assignee_id; new.created_by := old.created_by;");
  });

  it("closes the new functions to signed-out visitors", () => {
    for (const fn of ["wifs_task_support_can_assign(uuid)", "wifs_task_support_can_view(uuid, uuid)", "wifs_task_coassignee_allowed(uuid, uuid)", "wifs_task_support_people()"]) {
      expect(sql).toContain(`REVOKE EXECUTE ON FUNCTION public.${fn} FROM PUBLIC, anon;`);
      expect(sql).toContain(`GRANT EXECUTE ON FUNCTION public.${fn} TO authenticated, service_role;`);
    }
  });
});

describe("task assignment scope on the Tasks page", () => {
  const support: TaskSupportPerson[] = [
    { id: "ado", full_name: "Dev Ado", employee_code: "W3", assignable: false },
    { id: "emp", full_name: "Esha Employee", employee_code: "W6", assignable: true },
  ];

  it("offers existing choices plus only the people the database marks assignable", () => {
    const options = assignableOptions([{ id: "rep", full_name: "Ravi Report", employee_code: null }, { id: "emp", full_name: "Esha Employee", employee_code: "W6" }], support);
    expect(options).toEqual([{ value: "rep", label: "Ravi Report" }, { value: "emp", label: "Esha Employee", hint: "W6" }]);
    expect(assignableOptions([], support).map((o) => o.value)).toEqual(["emp"]);
  });

  it("opens task managing through support only with create permission and someone to assign", () => {
    expect(taskManageAccess({ roleManage: false, canCreate: true, support }).canManage).toBe(true);
    expect(taskManageAccess({ roleManage: false, canCreate: false, support }).canManage).toBe(false);
    expect(taskManageAccess({ roleManage: false, canCreate: true, support: [support[0] as TaskSupportPerson] }).canManage).toBe(true);
    expect(taskManageAccess({ roleManage: true, canCreate: true, support: [] })).toEqual({ roleManage: true, supportManage: false, selfManage: true, canManage: true });
  });

  it("offers Self first to every user who can create tasks, and not to users who cannot", () => {
    const options = [{ value: "me", label: "My name" }, { value: "rep", label: "Ravi Report" }];
    expect(withSelfOption(options, "me", true)).toEqual([{ value: "me", label: "Self", pinned: true }, { value: "rep", label: "Ravi Report" }]);
    expect(withSelfOption(options, "me", false)).toEqual([{ value: "rep", label: "Ravi Report" }]);
  });

  it("lets a task creator edit their own self-assigned task without widening other access", () => {
    const selfOnly = { roleManage: false, supportManage: false, selfManage: true };
    expect(canOpenTaskEditor({ access: selfOnly, isAdmin: false, userId: "me", task: { assignee_id: "me", created_by: "me" } })).toBe(true);
    expect(canOpenTaskEditor({ access: selfOnly, isAdmin: false, userId: "me", task: { assignee_id: "me", created_by: "boss" } })).toBe(false);
    expect(canOpenTaskEditor({ access: selfOnly, isAdmin: false, userId: "me", task: { assignee_id: "other", created_by: "me" } })).toBe(false);
  });

  it("lets a support-only manager edit only tasks they created, and leaves the existing rule alone", () => {
    const supportOnly = { roleManage: false, supportManage: true };
    expect(canOpenTaskEditor({ access: supportOnly, isAdmin: false, userId: "me", task: { assignee_id: "emp", created_by: "me" } })).toBe(true);
    expect(canOpenTaskEditor({ access: supportOnly, isAdmin: false, userId: "me", task: { assignee_id: "ado", created_by: "boss" } })).toBe(false);
    const byRole = { roleManage: true, supportManage: false };
    expect(canOpenTaskEditor({ access: byRole, isAdmin: false, userId: "me", task: { assignee_id: "rep", created_by: "boss" } })).toBe(true);
    expect(canOpenTaskEditor({ access: byRole, isAdmin: false, userId: "me", task: { assignee_id: "me", created_by: "boss" } })).toBe(false);
    expect(canOpenTaskEditor({ access: byRole, isAdmin: true, userId: "me", task: { assignee_id: "me", created_by: "boss" } })).toBe(true);
    expect(canOpenTaskEditor({ access: { roleManage: false, supportManage: false }, isAdmin: false, userId: "me", task: { assignee_id: "x", created_by: "me" } })).toBe(false);
  });

  it("shows a supported subject's name on a task without overwriting names already available", () => {
    const [task] = withSupportNames([{ assignee_id: "ado", assignee: null, task_assignees: [{ user_id: "emp", profile: { full_name: "Known" } }, { user_id: "zz", profile: null }] }], support);
    expect(task?.assignee).toEqual({ full_name: "Dev Ado" });
    expect(task?.task_assignees).toEqual([{ user_id: "emp", profile: { full_name: "Known" } }, { user_id: "zz", profile: null }]);
  });
});
