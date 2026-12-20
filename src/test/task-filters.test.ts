import { describe, expect, it } from "vitest";
import { TASK_QUICK_FILTERS, TASK_STATUSES, localDateISO, matchesQuickFilter, quickFilterCounts } from "@/lib/tasks";

const today = "2026-12-20";
const tasks = [
  { status: "IN_PROGRESS", due_date: "2026-12-25" },
  { status: "AWAITING_RESPONSE", due_date: "2026-12-20" },
  { status: "NOT_STARTED", due_date: "2026-12-01" },
  { status: "COMPLETED", due_date: "2026-12-01" },
  { status: "COMPLETED", due_date: "2026-12-30" },
  { status: "ON_HOLD", due_date: null },
];

describe("task quick filters", () => {
  it("offers All, Upcoming, Due today, Overdue and Completed in that order", () => {
    expect(TASK_QUICK_FILTERS.map(([, text]) => text)).toEqual(["All", "Upcoming", "Due today", "Overdue", "Completed"]);
  });
  it("Upcoming: due after today and not completed", () => {
    expect(tasks.filter((t) => matchesQuickFilter(t, "UPCOMING", today))).toEqual([tasks[0]]);
  });
  it("Due today: due today and not completed", () => {
    expect(tasks.filter((t) => matchesQuickFilter(t, "DUE_TODAY", today))).toEqual([tasks[1]]);
    expect(matchesQuickFilter({ status: "COMPLETED", due_date: today }, "DUE_TODAY", today)).toBe(false);
  });
  it("Overdue: due before today and not completed", () => {
    expect(tasks.filter((t) => matchesQuickFilter(t, "OVERDUE", today))).toEqual([tasks[2]]);
  });
  it("Completed: status completed, whatever the due date", () => {
    expect(tasks.filter((t) => matchesQuickFilter(t, "COMPLETED", today))).toEqual([tasks[3], tasks[4]]);
  });
  it("counts every filter over the tasks it is given", () => {
    expect(quickFilterCounts(tasks, today)).toEqual({ ALL: 6, UPCOMING: 1, DUE_TODAY: 1, OVERDUE: 1, COMPLETED: 2 });
  });
  it("uses the device's local date for today", () => {
    expect(localDateISO(new Date(2026, 11, 20, 23, 59))).toBe("2026-12-20");
    expect(localDateISO(new Date(2026, 0, 5, 0, 1))).toBe("2026-01-05");
  });
  it("includes the Awaiting response status", () => {
    expect(TASK_STATUSES).toContain("AWAITING_RESPONSE");
  });
});
