/** Client-side helpers for support-based task scope. The database decides access; these only shape what is shown. */
export type TaskSupportPerson = { id: string; full_name: string; employee_code: string | null; assignable: boolean };
export type AssignOption = { value: string; label: string; hint?: string; pinned?: boolean };

/** Existing assignee choices first, then people the database says are assignable through a support relationship. */
export function assignableOptions(
  people: { id: string; full_name: string; employee_code?: string | null }[],
  support: TaskSupportPerson[],
): AssignOption[] {
  const options = new Map<string, AssignOption>();
  const add = (id: string, label: string, code: string | null | undefined) => {
    if (!options.has(id)) options.set(id, code ? { value: id, label, hint: code } : { value: id, label });
  };
  for (const person of people) add(person.id, person.full_name, person.employee_code);
  for (const person of support) if (person.assignable) add(person.id, person.full_name, person.employee_code);
  return [...options.values()];
}

/** Put Self first for every user whose role may create tasks, without duplicating an existing self option. */
export function withSelfOption(options: AssignOption[], userId: string | undefined, canCreate: boolean): AssignOption[] {
  const others = options.filter((option) => option.value !== userId);
  return userId && canCreate ? [{ value: userId, label: "Self", pinned: true }, ...others] : others;
}

/** Existing role and support scopes are unchanged; Tasks > Create also allows creating a task for Self. */
export function taskManageAccess(input: { roleManage: boolean; canCreate: boolean; support: TaskSupportPerson[] }) {
  const supportManage = input.canCreate && input.support.some((person) => person.assignable);
  const selfManage = input.canCreate;
  return { roleManage: input.roleManage, supportManage, selfManage, canManage: input.roleManage || supportManage || selfManage };
}

/** Self-created, self-assigned tasks are editable; all existing role and support editing rules stay as they were. */
export function canOpenTaskEditor(input: {
  access: { roleManage: boolean; supportManage: boolean; selfManage?: boolean }; isAdmin: boolean; userId: string | undefined;
  task: { assignee_id: string; created_by: string | null };
}): boolean {
  const { access, isAdmin, userId, task } = input;
  if (access.selfManage && !!userId && task.created_by === userId && task.assignee_id === userId) return true;
  if (access.roleManage) return isAdmin || task.assignee_id !== userId || task.created_by === userId;
  return access.supportManage && !!userId && task.created_by === userId;
}

type NamedTask = {
  assignee_id: string; assignee: { full_name: string } | null;
  task_assignees: { user_id: string; profile: { full_name: string } | null }[];
};

/** Fills in names the viewer cannot read from the user list but is related to through a support assignment. */
export function withSupportNames<T extends NamedTask>(tasks: T[], support: TaskSupportPerson[]): T[] {
  if (!support.length) return tasks;
  const names = new Map(support.map((person) => [person.id, person.full_name]));
  const named = (id: string, current: { full_name: string } | null) => current ?? (names.has(id) ? { full_name: names.get(id) ?? "" } : null);
  return tasks.map((task) => ({
    ...task,
    assignee: named(task.assignee_id, task.assignee),
    task_assignees: (task.task_assignees ?? []).map((entry) => ({ ...entry, profile: named(entry.user_id, entry.profile) })),
  }));
}
