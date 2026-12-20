import { useContext, useState } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { Plus, Save, RefreshCw, ShieldCheck, Trash2 } from "lucide-react";
import { z } from "zod";
import { supabase } from "@/integrations/supabase/client";
import type { Database } from "@/integrations/supabase/types";
import { useAuth } from "@/lib/auth";
import { adminAttendanceSchema, attendanceLocalParts, attendanceRefreshKeys, attendanceRequest, attendanceTime, canManageAttendance, planSessionSaves, type SessionDraft } from "@/lib/attendance";
import { duration } from "@/lib/format";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import { SearchSelect } from "@/components/ui/search-select";
import { PendingContext } from "@/components/ui/pending";
import { Dialog, DialogContent, DialogDescription, DialogHeader, DialogTitle } from "@/components/ui/dialog";
import { useAttendanceRules } from "@/components/AttendanceCard";

type Attendance = Database["public"]["Tables"]["attendance"]["Row"];
const resultSchema = z.object({ record: z.object({ id: z.string(), attendance_date: z.string() }).passthrough(), payroll_review_months: z.array(z.string()) });
const snapshotSchema = z.object({ attendance_date: z.string(), check_in_time: z.string().nullable(), check_out_time: z.string().nullable() });
const auditSchema = z.object({ reason: z.string(), before: snapshotSchema.nullable(), after: snapshotSchema });

export function AdminAttendanceManagement() {
  const { roles } = useAuth();
  const [open, setOpen] = useState(false);
  if (!canManageAttendance(roles)) return null;
  return (
    <Dialog open={open} onOpenChange={setOpen}>
      <Button onClick={() => setOpen(true)}><ShieldCheck />Manage Employee Attendance</Button>
      <DialogContent className="max-w-5xl">
        <DialogHeader>
          <DialogTitle>Manage Employee Attendance</DialogTitle>
          <DialogDescription>Select a user and date to add or correct attendance. Every change requires a reason and is recorded in the correction history.</DialogDescription>
        </DialogHeader>
        <Management />
      </DialogContent>
    </Dialog>
  );
}

function Management() {
  const { user } = useAuth();
  const rules = useAttendanceRules();
  const scope = useContext(PendingContext);
  const busy = !!scope?.busy;
  const [employee, setEmployee] = useState("");
  const [date, setDate] = useState("");
  const selectedDate = date || rules.data?.today || "";
  const timezone = rules.data?.timezone ?? "Asia/Kolkata";
  const people = useQuery({
    queryKey: ["admin-attendance-people", user?.id], retry: false, networkMode: "always",
    queryFn: async () => {
      if (!user) throw new Error("Sign in is required.");
      const permitted = await attendanceRequest((signal) => supabase.rpc("is_admin", { _user_id: user.id }).abortSignal(signal));
      if (permitted.error || !permitted.data) throw new Error("Only Admin and Super Admin can manage attendance.");
      const rows: { id: string; full_name: string; email: string; employee_code: string | null }[] = [];
      for (let offset = 0; ; offset += 500) {
        const result = await attendanceRequest((signal) => supabase.from("profiles").select("id,full_name,email,employee_code")
          .order("full_name").order("id").range(offset, offset + 499).abortSignal(signal));
        if (result.error) throw new Error(result.error.message);
        rows.push(...(result.data ?? []));
        if ((result.data?.length ?? 0) < 500) return rows;
      }
    },
  });
  const records = useQuery({
    queryKey: ["admin-attendance", user?.id, employee, selectedDate],
    enabled: !!employee && !!selectedDate && !!people.data, retry: false, networkMode: "always", refetchOnWindowFocus: false,
    queryFn: async () => {
      const result = await attendanceRequest((signal) => supabase.from("attendance").select("*").eq("employee_id", employee)
        .eq("attendance_date", selectedDate).order("check_in_time").order("id").abortSignal(signal));
      if (result.error) throw new Error(result.error.message);
      return result.data ?? [];
    },
  });
  const audit = useQuery({
    queryKey: ["attendance-audit", user?.id, employee], enabled: !!employee && !!people.data,
    retry: false, networkMode: "always",
    queryFn: async () => {
      const result = await attendanceRequest((signal) => supabase.from("audit_logs").select("id,actor_id,created_at,details")
        .eq("entity", "attendance").in("action", ["ATTENDANCE_ADMIN_CREATED", "ATTENDANCE_ADMIN_UPDATED"])
        .eq("details->>employee_id", employee).order("created_at", { ascending: false }).limit(30).abortSignal(signal));
      if (result.error) throw new Error(result.error.message);
      return result.data ?? [];
    },
  });

  return <section>
    <div className="grid gap-4 md:grid-cols-2">
      <div className="space-y-2"><Label>User</Label><SearchSelect byRole aria-label="Attendance user" options={(people.data ?? []).map((p) => ({ value: p.id, label: `${p.full_name}${p.employee_code ? ` (${p.employee_code})` : ""}`, hint: p.email }))} value={employee} onChange={setEmployee} placeholder={people.isLoading ? "Loading users…" : "Search users…"} disabled={busy || !people.data} /></div>
      <div className="space-y-2"><Label htmlFor="attendance-lookup-date">Attendance date</Label><Input id="attendance-lookup-date" type="date" value={selectedDate} max={rules.data?.today} onChange={(e) => setDate(e.target.value)} disabled={busy} /></div>
    </div>
    {(people.error || records.error || rules.error) && <div className="mt-3 space-y-2 text-sm text-destructive" role="alert"><p>Attendance could not be loaded. Check your connection and try again.</p><Button variant="outline" onClick={async () => { await Promise.all([people.refetch(), records.refetch(), rules.refetch()]); }}><RefreshCw />Retry</Button></div>}
    {employee && records.isLoading && <p className="mt-4 text-sm text-muted-foreground">Loading attendance…</p>}
    {employee && records.data && !records.error && rules.data && <Editor key={`${employee}:${selectedDate}:${records.data.map((r) => `${r.id}@${r.updated_at}`).join(",")}`} employee={employee} date={selectedDate} records={records.data} timezone={timezone} today={rules.data.today} onDateChanged={setDate} />}
    {employee && <div className="mt-6 border-t border-border pt-4">
      <h3 className="font-semibold">Correction history</h3>
      {audit.isLoading ? <p className="mt-2 text-sm text-muted-foreground">Loading correction history…</p> : audit.error ? <p className="mt-2 text-sm text-destructive" role="alert">Correction history could not be loaded.</p> : !audit.data?.length ? <p className="mt-2 text-sm text-muted-foreground">No administrator corrections recorded.</p> : <ul className="mt-3 divide-y divide-border">{audit.data.map((entry) => {
        const parsed = auditSchema.safeParse(entry.details);
        if (!parsed.success) return null;
        const details = parsed.data;
        const administrator = people.data?.find((p) => p.id === entry.actor_id)?.full_name ?? "Administrator";
        const times = (snapshot: z.infer<typeof snapshotSchema> | null) => {
          if (!snapshot) return "No previous record";
          const checkout = attendanceLocalParts(snapshot.check_out_time, timezone);
          const nextDay = checkout.date && checkout.date !== snapshot.attendance_date ? ` (${checkout.date})` : "";
          return `${snapshot.attendance_date} · ${attendanceTime(snapshot.check_in_time, timezone)} → ${attendanceTime(snapshot.check_out_time, timezone)}${nextDay}`;
        };
        return <li key={entry.id} className="space-y-1 py-3 text-sm"><p className="font-medium">{administrator} · {new Date(entry.created_at).toLocaleString("en-IN", { timeZone: timezone })}</p><p className="break-words">{details.reason}</p><p className="text-muted-foreground">Before: {times(details.before)}</p><p>After: {times(details.after)}</p></li>;
      })}</ul>}
    </div>}
  </section>;
}

function Editor({ employee, date, records, timezone, today, onDateChanged }: { employee: string; date: string; records: Attendance[]; timezone: string; today: string; onDateChanged: (date: string) => void }) {
  const qc = useQueryClient();
  const { user } = useAuth();
  const scope = useContext(PendingContext);
  const blank = (key: string): SessionDraft => ({ key, id: null, updatedAt: null, savedDate: null, checkIn: "", checkOut: "", checkoutDate: date, saved: null });
  // A day with no attendance starts with one empty session, so saving creates the day's first entry.
  const [sessions, setSessions] = useState<SessionDraft[]>(() => records.length ? records.map((r) => {
    const out = attendanceLocalParts(r.check_out_time, timezone);
    const saved = { checkIn: attendanceLocalParts(r.check_in_time, timezone).time, checkOut: out.time, checkoutDate: out.date || r.attendance_date };
    return { key: r.id, id: r.id, updatedAt: r.updated_at, savedDate: r.attendance_date, ...saved, saved };
  }) : [blank("new-0")]);
  const [added, setAdded] = useState(1);
  const [editDate, setEditDate] = useState(records[0]?.attendance_date ?? date);
  const [reason, setReason] = useState("");
  const [error, setError] = useState("");
  const update = (key: string, patch: Partial<SessionDraft>) => setSessions((list) => list.map((s) => s.key === key ? { ...s, ...patch } : s));
  const addSession = () => { setSessions((list) => [...list, { ...blank(`new-${added}`), checkoutDate: editDate }]); setAdded((n) => n + 1); };
  const plan = planSessionSaves({ employeeId: employee, date: editDate, reason, sessions });
  const totalMinutes = records.reduce((sum, r) => sum + (r.worked_minutes ?? 0), 0);
  const save = async () => {
    setError("");
    let savedCount = 0;
    let current = 0;
    try {
      const payloads = plan.map((item) => { current = item.number; return adminAttendanceSchema.parse(item.payload); });
      let lastDate = editDate;
      const review = new Set<string>();
      for (const [index, payload] of payloads.entries()) {
        current = plan[index]?.number ?? 0;
        const response = await attendanceRequest((signal) => supabase.rpc("admin_save_attendance", { _payload: payload }).abortSignal(signal));
        if (response.error) throw new Error(response.error.message);
        const result = resultSchema.parse(response.data);
        const saved = result.record as Attendance;
        savedCount += 1; lastDate = saved.attendance_date;
        for (const month of result.payroll_review_months) review.add(month.slice(0, 7));
        qc.setQueryData<Attendance[]>(["attendance-today", employee, saved.attendance_date], (previous) => [...(previous ?? []).filter((r) => r.id !== saved.id), saved].sort((a, b) => (a.check_in_time ?? "").localeCompare(b.check_in_time ?? "")));
        if (user) qc.setQueryData<Attendance[]>(["admin-attendance", user.id, employee, saved.attendance_date], (previous) => [...(previous ?? []).filter((r) => r.id !== saved.id), saved].sort((a, b) => (a.check_in_time ?? "").localeCompare(b.check_in_time ?? "")));
      }
      toast.success(savedCount > 1 ? `${savedCount} attendance sessions saved` : "Attendance saved");
      if (review.size) toast.warning(`Finalized payroll needs review for ${[...review].join(", ")}. Reopen and recalculate it; finalized amounts were not changed.`);
      for (const key of attendanceRefreshKeys) void qc.invalidateQueries({ queryKey: [key] }).catch(() => undefined);
      onDateChanged(lastDate);
    } catch (failure) {
      const detail = failure instanceof z.ZodError ? failure.issues[0]?.message ?? "Check the attendance fields." : failure instanceof Error ? failure.message : "Attendance could not be saved.";
      const message = `${sessions.length > 1 && current ? `Session ${current}: ` : ""}${detail}${savedCount ? ` ${savedCount} other session${savedCount > 1 ? "s were" : " was"} saved.` : ""}`;
      setError(message); toast.error(message);
      // A failed/lost response must not trigger a second automatic write.
      for (const key of savedCount ? attendanceRefreshKeys : ["admin-attendance"]) void qc.invalidateQueries({ queryKey: [key] }).catch(() => undefined);
    }
  };
  const busy = !!scope?.busy;
  const severalSaved = records.length > 1;
  return <div className="mt-4 space-y-4">
    <p className="text-sm text-muted-foreground">{records.length ? `${records.length} saved session${records.length > 1 ? "s" : ""} · day total ${Math.floor(totalMinutes / 60)}h ${totalMinutes % 60}m` : "No attendance recorded for this user and date. Saving a session creates the day's attendance."}</p>
    <div className="max-w-xs space-y-2"><Label htmlFor="admin-att-date">Record date</Label><Input id="admin-att-date" type="date" value={editDate} max={today} disabled={busy || severalSaved} onChange={(e) => { const next = e.target.value; setSessions((list) => list.map((s) => s.checkoutDate === editDate ? { ...s, checkoutDate: next } : s)); setEditDate(next); }} />
      {severalSaved && <p className="text-xs text-muted-foreground">The date cannot be changed while the day has several saved sessions.</p>}</div>
    <ul className="space-y-3" aria-label="Attendance sessions">
      {sessions.map((s, i) => {
        const record = records.find((r) => r.id === s.id);
        return <li key={s.key} className="rounded-lg border border-border p-3">
          <div className="mb-2 flex flex-wrap items-center justify-between gap-2">
            <p className="text-sm font-medium">Session {i + 1}<span className="ml-2 font-normal text-muted-foreground">{record ? `${duration(record.check_in_time, record.check_out_time)} · ${record.status === "checked_in" ? "Working" : "Checked out"}` : "New — not saved yet"}</span></p>
            {!s.id && <Button type="button" variant="ghost" size="sm" disabled={busy} aria-label={`Remove session ${i + 1}`} onClick={() => setSessions((list) => list.filter((x) => x.key !== s.key))}><Trash2 />Remove</Button>}
          </div>
          <div className="grid gap-3 sm:grid-cols-3">
            <div className="space-y-2"><Label htmlFor={`admin-att-in-${s.key}`}>Check-in time</Label><Input id={`admin-att-in-${s.key}`} type="time" step="1" value={s.checkIn} disabled={busy} onChange={(e) => update(s.key, { checkIn: e.target.value })} /></div>
            <div className="space-y-2"><Label htmlFor={`admin-att-out-${s.key}`}>Check-out time</Label><Input id={`admin-att-out-${s.key}`} type="time" step="1" value={s.checkOut} disabled={busy} onChange={(e) => update(s.key, { checkOut: e.target.value })} /></div>
            <div className="space-y-2"><Label htmlFor={`admin-att-out-date-${s.key}`}>Check-out date</Label><Input id={`admin-att-out-date-${s.key}`} type="date" value={s.checkoutDate} min={editDate} max={today} disabled={busy || !s.checkOut} onChange={(e) => update(s.key, { checkoutDate: e.target.value })} /></div>
          </div>
        </li>;
      })}
    </ul>
    <Button type="button" variant="outline" disabled={busy} onClick={addSession}><Plus />Add session</Button>
    <p className="text-xs text-muted-foreground">Each session is saved as its own entry for this user and date. Office timezone: {timezone}</p>
    <div className="space-y-2"><Label htmlFor="admin-att-reason">Correction reason (required)</Label><Textarea id="admin-att-reason" value={reason} maxLength={2000} disabled={busy} onChange={(e) => setReason(e.target.value)} /></div>
    {error && <p role="alert" className="text-sm text-destructive">{error}</p>}
    <Button onClick={save} disabled={!plan.length || plan.some((item) => !item.payload.check_in_time) || !reason.trim()}><Save />Save Changes</Button>
  </div>;
}