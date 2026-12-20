import { afterEach, describe, expect, it, vi } from "vitest";
import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { adminAttendanceSchema, attendanceLocalParts, attendanceRequest, attendanceTime, canManageAttendance, locationTone, planSessionSaves, type SessionDraft } from "@/lib/attendance";

afterEach(() => vi.useRealTimers());

describe("attendance validation and recovery", () => {
  it("displays attendance timestamps in the configured office timezone", () => {
    expect(attendanceTime("2026-12-05T19:00:00Z", "Asia/Kolkata"))
      .toMatch(/12:30\s*am/i);
  });
  it("only accepts a server-approved location as success", () => {
    expect(locationTone("OK")).toBe("success");
    expect(locationTone("POOR_ACCURACY")).toBe("warning");
    expect(locationTone("OUTSIDE_OFFICE")).toBe("error");
  });

  it("bounds a stalled request and aborts it", async () => {
    vi.useFakeTimers();
    let signal: AbortSignal | undefined;
    const request = attendanceRequest((value) => {
      signal = value;
      return new Promise<never>(() => {});
    }, 25000);
    const failure = expect(request).rejects.toThrow("REQUEST_TIMEOUT");
    await vi.advanceTimersByTimeAsync(25000);
    await failure;
    expect(signal?.aborted).toBe(true);
  });

  it("propagates failed requests without retrying", async () => {
    const send = vi.fn(() => Promise.reject(new Error("POOR_ACCURACY")));
    await expect(attendanceRequest(send)).rejects.toThrow("POOR_ACCURACY");
    expect(send).toHaveBeenCalledTimes(1);
  });

  it("returns the actual saved result", async () => {
    await expect(attendanceRequest(() => Promise.resolve({ status: "checked_out" })))
      .resolves.toEqual({ status: "checked_out" });
  });
});

describe("manual attendance correction rules", () => {
  it("shows attendance management only to Admin and Super Admin", () => {
    expect(canManageAttendance(["admin"])).toBe(true);
    expect(canManageAttendance(["super_admin"])).toBe(true);
    for (const role of ["hr", "manager", "ado", "agent", "employee"]) {
      expect(canManageAttendance([role])).toBe(false);
    }
    expect(canManageAttendance([])).toBe(false);
  });
  const payload = {
    employee_id: "00000000-0000-4000-8000-000000000001", record_id: null, expected_updated_at: null,
    attendance_date: "2026-12-04", check_in_time: "09:00", check_out_time: "18:00", checkout_date: "2026-12-04", reason: "Correct missed checkout",
  };
  it("requires a nonblank correction reason", () => {
    expect(adminAttendanceSchema.safeParse({ ...payload, reason: "   " }).success).toBe(false);
    expect(adminAttendanceSchema.safeParse(payload).success).toBe(true);
  });
  it("rejects checkout earlier than check-in on the same date", () => {
    expect(adminAttendanceSchema.safeParse({ ...payload, check_out_time: "08:00" }).success).toBe(false);
  });
  it("accepts explicit next-day checkout for an overnight session", () => {
    expect(adminAttendanceSchema.safeParse({ ...payload, check_in_time: "22:00", check_out_time: "06:00", checkout_date: "2026-12-05" }).success).toBe(true);
  });
  it("rejects a checkout date beyond the next day", () => {
    expect(adminAttendanceSchema.safeParse({ ...payload, checkout_date: "2026-12-06" }).success).toBe(false);
  });
  it("preserves the office-local midnight date and seconds when editing", () => {
    expect(attendanceLocalParts("2026-12-04T19:01:23Z", "Asia/Kolkata"))
      .toEqual({ date: "2026-12-05", time: "00:31:23" });
  });
});
describe("attendance sessions", () => {
  const saved = (id: string, checkIn: string, checkOut: string): SessionDraft => ({
    key: id, id, updatedAt: "2026-12-10T10:00:00Z", savedDate: "2026-12-10", checkIn, checkOut, checkoutDate: "2026-12-10",
    saved: { checkIn, checkOut, checkoutDate: "2026-12-10" },
  });
  const added = (key: string, checkIn: string, checkOut: string): SessionDraft => ({
    key, id: null, updatedAt: null, savedDate: null, checkIn, checkOut, checkoutDate: "2026-12-10", saved: null,
  });
  const input = { employeeId: "00000000-0000-4000-8000-000000000001", date: "2026-12-10", reason: "Missed sessions" };

  it("creates the day's attendance when the day has no record, for a past date too", () => {
    const plan = planSessionSaves({ ...input, date: "2026-11-03", sessions: [{ ...added("new-0", "09:00", "12:00"), checkoutDate: "2026-11-03" }] });
    expect(plan).toHaveLength(1);
    expect(plan[0]?.payload).toMatchObject({ record_id: null, new_session: true, attendance_date: "2026-11-03", check_in_time: "09:00", check_out_time: "12:00" });
    expect(adminAttendanceSchema.safeParse(plan[0]?.payload).success).toBe(true);
  });
  it("saves every added session as its own entry under the same user and date", () => {
    const plan = planSessionSaves({ ...input, sessions: [added("new-0", "09:00", "12:00"), added("new-1", "13:00", "17:00")] });
    expect(plan.map((item) => item.payload.new_session)).toEqual([true, true]);
    expect(new Set(plan.map((item) => `${item.payload.employee_id}|${item.payload.attendance_date}`)).size).toBe(1);
    expect(plan.map((item) => item.payload.check_in_time)).toEqual(["09:00", "13:00"]);
  });
  it("leaves unchanged saved sessions alone and adds only the new one", () => {
    const plan = planSessionSaves({ ...input, sessions: [saved("a", "09:00:00", "12:00:00"), added("new-0", "13:00", "17:00")] });
    expect(plan.map((item) => item.number)).toEqual([2]);
  });
  it("corrects a changed saved session in place, never as a new entry", () => {
    const plan = planSessionSaves({ ...input, sessions: [{ ...saved("a", "09:00:00", "12:00:00"), checkOut: "12:30:00" }] });
    expect(plan[0]?.payload).toMatchObject({ record_id: "a", expected_updated_at: "2026-12-10T10:00:00Z", check_out_time: "12:30:00" });
    expect(plan[0]?.payload).not.toHaveProperty("new_session");
  });
  it("saves nothing once an added session is removed from the form", () => {
    const sessions = [saved("a", "09:00:00", "12:00:00"), added("new-0", "13:00", "17:00")].filter((s) => s.key !== "new-0");
    expect(planSessionSaves({ ...input, sessions })).toEqual([]);
  });
});

describe("attendance database rules for this change", () => {
  const sql = readFileSync(resolve(process.cwd(), ".lovable/phase6/attendance_tasks.sql"), "utf8");
  it("skips the location check only when no office location is assigned", () => {
    expect(sql).toContain("IF NOT public.wifs_attendance_office_assigned(_uid) THEN RETURN; END IF;");
    for (const kept of ["NO_AUTHORIZED_LOCATION", "LOCATION_REQUIRED", "INVALID_LOCATION", "OFFICE_NOT_CONFIGURED", "OUTSIDE_OFFICE", "POOR_ACCURACY"]) expect(sql).toContain(`RAISE EXCEPTION '${kept}'`);
    expect(sql).toContain("_gps := coalesce(_gps,true) AND public.wifs_attendance_office_assigned(auth.uid());");
  });
  it("keeps attendance management to Admin and Super Admin, with a reason and no overlaps", () => {
    expect(sql).toContain("IF _actor IS NULL OR NOT public.is_admin(_actor) THEN RAISE EXCEPTION 'Only Admin and Super Admin can manage attendance.'");
    expect(sql).toContain("A reason is required for every attendance correction.");
    expect(sql).toContain("Attendance times overlap another session for this user.");
    expect(sql).toContain("ELSIF NOT _new THEN");
  });
  it("adds the Awaiting response task status and no tables", () => {
    expect(sql).toContain("ADD VALUE IF NOT EXISTS 'AWAITING_RESPONSE'");
    expect(sql).not.toMatch(/CREATE TABLE|DROP |DELETE FROM/i);
  });
});
