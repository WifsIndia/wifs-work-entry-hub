export const TASK_TYPES: [string, string][] = [
  ["NEW_BUSINESS", "New Business"], ["SERVICING", "Servicing"], ["OPERATION", "Operation"], ["RENEWAL", "Renewal"], ["OTHER", "Other"],
];
export function taskTypeLabel(type: string | null | undefined, other?: string | null) {
  if (!type) return "";
  if (type === "OTHER") return other?.trim() || "Other";
  return TASK_TYPES.find(([k]) => k === type)?.[1] ?? type;
}
export function taskCompanyLabel(t: { company?: { name: string } | null; company_other?: string | null }) {
  return t.company?.name ?? t.company_other?.trim() ?? "";
}

export const TASK_STATUSES = ["NOT_STARTED", "IN_PROGRESS", "AWAITING_RESPONSE", "ON_HOLD", "COMPLETED", "CANCELLED"] as const;

/** Today's date (YYYY-MM-DD) on the user's own device clock. */
export function localDateISO(now: Date = new Date()): string {
  const pad = (n: number) => String(n).padStart(2, "0");
  return `${now.getFullYear()}-${pad(now.getMonth() + 1)}-${pad(now.getDate())}`;
}

export const TASK_QUICK_FILTERS = [
  ["ALL", "All"], ["UPCOMING", "Upcoming"], ["DUE_TODAY", "Due today"], ["OVERDUE", "Overdue"], ["COMPLETED", "Completed"],
] as const;
export type TaskQuickFilter = (typeof TASK_QUICK_FILTERS)[number][0];
type DatedTask = { status: string; due_date: string | null };

export function matchesQuickFilter(task: DatedTask, filter: TaskQuickFilter, today: string): boolean {
  if (filter === "ALL") return true;
  const done = task.status === "COMPLETED";
  if (filter === "COMPLETED") return done;
  if (done || !task.due_date) return false;
  if (filter === "UPCOMING") return task.due_date > today;
  if (filter === "DUE_TODAY") return task.due_date === today;
  return task.due_date < today;
}

export function quickFilterCounts(tasks: readonly DatedTask[], today: string): Record<TaskQuickFilter, number> {
  const counts: Record<TaskQuickFilter, number> = { ALL: 0, UPCOMING: 0, DUE_TODAY: 0, OVERDUE: 0, COMPLETED: 0 };
  for (const task of tasks) for (const [key] of TASK_QUICK_FILTERS) if (matchesQuickFilter(task, key, today)) counts[key] += 1;
  return counts;
}
