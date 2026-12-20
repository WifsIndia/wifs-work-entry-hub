/** Client-side helpers for support-based task scope. The database decides access; these only shape what is shown. */
export type TaskSupportPerson = { id: string; full_name: string; employee_code: string | null; assignable: boolean };
export type AssignOption = { value: string; label: string; hint?: string };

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

/** Role-based managing is unchanged; a support relationship adds it only when the role may create tasks and someone is assignable. */
export function taskManageAccess(input: { roleManage: boolean; canCreate: boolean; support: TaskSupportPerson[] }) {
  const supportManage = input.canCreate && input.support.some((person) => person.assignable);
  return { roleManage: input.roleManage, supportManage, canManage: input.roleManage || supportManage };
}

/** A task can be opened for editing as before; someone managing only through support may edit only tasks they created. */
export function canOpenTaskEditor(input: {
  access: { roleManage: boolean; supportManage: boolean }; isAdmin: boolean; userId: string | undefined;
  task: { assignee_id: string; created_by: string | null };
}): boolean {
  const { access, isAdmin, userId, task } = input;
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
