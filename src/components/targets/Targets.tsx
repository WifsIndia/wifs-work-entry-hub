import { useMemo, useState } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { AlertTriangle, Plus, Target as TargetIcon, Trash2 } from "lucide-react";
import { toast } from "sonner";
import { supabase } from "@/integrations/supabase/client";
import { useAuth } from "@/lib/auth";
import { usePermissions } from "@/lib/permissions";
import { todayISO } from "@/lib/format";
import { rupees } from "@/lib/business";
import { ASSIGN_ROLES, TARGET_ROLE_LABELS, assignCandidates, assignPool, canDeleteTarget, hasSameTarget, splitRecipients, targetKind, type Assignee, type AssignMode, type TargetKind, canEditTarget, daysLeft, duplicateOf, loadTargets, lockedTargetOwner, targetOwnerOptions, percent, periodEnd, PERIOD_LABELS, PERIODS, type Period, type Target, type TargetPerson, type TargetProgress } from "@/lib/targets";
import { Empty, Loading } from "@/components/AppShell";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import { Checkbox } from "@/components/ui/checkbox";
import { Progress } from "@/components/ui/progress";
import { Badge } from "@/components/ui/badge";
import { Tabs, TabsList, TabsTrigger } from "@/components/ui/tabs";
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from "@/components/ui/select";
import { MultiSearchSelect, SearchSelect } from "@/components/ui/search-select";
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from "@/components/ui/dialog";

export const TARGETS_KEY = ["sales-targets"];
export function useTargets(enabled = true) {
  const { user } = useAuth();
  return useQuery({ queryKey: [...TARGETS_KEY, user?.id], enabled: enabled && !!user?.id, queryFn: loadTargets, staleTime: 30_000 });
}
function useScopeOptions() {
  return useQuery({
    queryKey: ["target-scope-options"], staleTime: 5 * 60_000,
    queryFn: async () => {
      const [c, k] = await Promise.all([
        supabase.from("companies").select("id, name, active, kind").order("name"),
        supabase.from("product_categories").select("id, name, active").order("sort_order"),
      ]);
      if (c.error) throw c.error; if (k.error) throw k.error;
      return { companies: c.data ?? [], categories: k.data ?? [] };
    },
  });
}
type CompanyOption = { id: string; name: string; active: boolean };
const DEFAULT_FILTERS = { period: "ALL", person: "", role: "ALL", company: "ALL", status: "ACTIVE", kind: "ALL" as "ALL" | TargetKind };

export function TargetsPage() {
  const { user } = useAuth();
  const qc = useQueryClient();
  const perms = usePermissions();
  const perm = perms.get("targets");
  const personal = perms.get("personal_targets");
  const assignment = perms.get("target_assignment");
  const q = useTargets();
  const scope = useScopeOptions();
  const [tab, setTab] = useState<"mine" | "team">("mine");
  const [flt, setFlt] = useState(DEFAULT_FILTERS);
  const [editing, setEditing] = useState<Target | "new" | null>(null);
  const uid = user?.id ?? "";
  const setFilter = (patch: Partial<typeof flt>) => setFlt((x) => ({ ...x, ...patch }));

  if (q.isLoading) return <Loading />;
  if (q.isError || !q.data) return <Empty>Couldn't load targets. {q.error instanceof Error ? q.error.message : ""}</Empty>;
  const { targets, progress, people, assignees } = q.data;
  const settable = people.filter((p) => p.can_set);
  const hasTeam = settable.length > 0;
  const owners = targetOwnerOptions(people, uid, perm, personal);
  const canCreate = owners.length > 0;
  const names = Object.fromEntries(people.map((p) => [p.id, p]));
  const allCompanies = scope.data?.companies ?? [];
  const companies = allCompanies.filter((c) => c.kind === "partner");
  const categories = scope.data?.categories ?? [];
  const team = tab === "team";

  const list = targets.filter((t) => (team ? t.employee_id !== uid : t.employee_id === uid)
    && (flt.period === "ALL" || t.period_type === flt.period)
    && (!team || !flt.person || t.employee_id === flt.person)
    && (!team || flt.role === "ALL" || names[t.employee_id]?.role === flt.role)
    && (flt.company === "ALL" || (flt.company === "NONE" ? !t.partner_company_id : t.partner_company_id === flt.company))
    && (flt.status === "ALL" || t.status === flt.status)
    && (flt.kind === "ALL" || targetKind(t) === flt.kind));
  const filtered = flt.period !== "ALL" || flt.company !== "ALL" || flt.status !== "ACTIVE" || flt.kind !== "ALL" || (team && (!!flt.person || flt.role !== "ALL"));

  const remove = async (t: Target) => {
    if (!window.confirm(`Delete this target for ${names[t.employee_id]?.full_name ?? "this person"}? This cannot be undone.`)) return;
    const { error, count } = await supabase.from("sales_targets").delete({ count: "exact" }).eq("id", t.id);
    if (error) return void toast.error(error.message);
    if (!count) return void toast.error("You cannot delete this target");
    toast.success("Target deleted");
    await qc.invalidateQueries({ queryKey: TARGETS_KEY });
  };

  return (
    <div className="space-y-4">
      <div className="grid min-w-0 gap-3 sm:grid-cols-[minmax(0,1fr)_auto] sm:items-center">
        <Tabs value={tab} onValueChange={(v) => { setTab(v as "mine" | "team"); setFilter({ person: "", role: "ALL" }); }}>
          <TabsList>
            <TabsTrigger value="mine">My targets</TabsTrigger>
            {hasTeam && <TabsTrigger value="team">Team targets</TabsTrigger>}
          </TabsList>
        </Tabs>
        {canCreate && <Button className="w-full sm:w-auto" onClick={() => setEditing("new")}><Plus className="size-4" /> New target</Button>}
      </div>
      <div className="space-y-3 rounded-xl border bg-card p-3" role="group" aria-label="Filters">
        <div className="grid gap-2 sm:grid-cols-2 lg:grid-cols-3 xl:grid-cols-5">
          {team && (
            <SearchSelect aria-label="User" byRole value={flt.person} onChange={(v) => setFilter({ person: v })} noneLabel="All users"
              options={settable.map((p) => ({ value: p.id, label: p.full_name }))} />
          )}
          {team && (
            <Select value={flt.role} onValueChange={(v) => setFilter({ role: v })}>
              <SelectTrigger aria-label="Role"><SelectValue /></SelectTrigger>
              <SelectContent><SelectItem value="ALL">All roles</SelectItem>{ASSIGN_ROLES.map((r) => <SelectItem key={r} value={r}>{TARGET_ROLE_LABELS[r]}</SelectItem>)}</SelectContent>
            </Select>
          )}
          <Select value={flt.company} onValueChange={(v) => setFilter({ company: v })}>
            <SelectTrigger aria-label="Company"><SelectValue /></SelectTrigger>
            <SelectContent>
              <SelectItem value="ALL">All companies</SelectItem><SelectItem value="NONE">Any company (no scope)</SelectItem>
              {companies.map((c) => <SelectItem key={c.id} value={c.id}>{c.name}</SelectItem>)}
            </SelectContent>
          </Select>
          <Select value={flt.status} onValueChange={(v) => setFilter({ status: v })}>
            <SelectTrigger aria-label="Status"><SelectValue /></SelectTrigger>
            <SelectContent><SelectItem value="ACTIVE">Active</SelectItem><SelectItem value="CLOSED">Closed</SelectItem><SelectItem value="ALL">All statuses</SelectItem></SelectContent>
          </Select>
          <Select value={flt.period} onValueChange={(v) => setFilter({ period: v })}>
            <SelectTrigger aria-label="Period"><SelectValue /></SelectTrigger>
            <SelectContent><SelectItem value="ALL">All periods</SelectItem>{PERIODS.map((p) => <SelectItem key={p} value={p}>{PERIOD_LABELS[p]}</SelectItem>)}</SelectContent>
          </Select>
        </div>
        <div className="grid gap-2 sm:grid-cols-[auto_minmax(0,1fr)] sm:items-center">
          <Tabs value={flt.kind} onValueChange={(v) => setFilter({ kind: v as "ALL" | TargetKind })}>
            <TabsList aria-label="Personal or assigned" className="grid w-full grid-cols-3 sm:w-auto">
              <TabsTrigger value="ALL">All</TabsTrigger>
              <TabsTrigger value="PERSONAL">Personal</TabsTrigger>
              <TabsTrigger value="ASSIGNED">Assigned</TabsTrigger>
            </TabsList>
          </Tabs>
          <p className="text-xs text-muted-foreground sm:text-right">{list.length} {list.length === 1 ? "target" : "targets"}</p>
        </div>
      </div>
      {list.length === 0 ? (
        <div className="rounded-xl border border-dashed">
          <Empty>{filtered ? "No targets for these filters." : team ? "No active team targets yet." : "You have no active targets yet."}</Empty>
        </div>
      ) : (
        <div className="grid gap-3 md:grid-cols-2">
          {list.map((t) => {
            const canSet = !!names[t.employee_id]?.can_set;
            return (
              <TargetCard key={t.id} t={t} p={progress[t.id]} person={names[t.employee_id]}
                companyName={companies.find((c) => c.id === t.partner_company_id)?.name}
                categoryName={categories.find((c) => c.id === t.category_id)?.name}
                setBy={t.set_by ? names[t.set_by]?.full_name : undefined}
                onEdit={canEditTarget(t, uid, canSet, perm, personal) ? () => setEditing(t) : undefined}
                onDelete={canDeleteTarget(canSet, assignment) ? () => void remove(t) : undefined} />
            );
          })}
        </div>
      )}
      {editing && (
        <TargetDialog target={editing === "new" ? null : editing} people={editing === "new" ? owners : people} lockedOwner={lockedTargetOwner(owners, uid)} targets={targets}
          companies={companies} categories={categories} onClose={() => setEditing(null)}
          assign={editing === "new" && assignment.create ? { uid, canSelf: personal.create, pool: perm.create ? assignees : [], companies: allCompanies.filter((c) => c.active) } : undefined} />
      )}
    </div>
  );
}

export function TargetBars({ t, p }: { t: Target; p?: TargetProgress }) {
  const conv = p?.conversions ?? 0, amt = p?.amount ?? 0;
  const cp = percent(conv, t.target_conversions), ap = percent(amt, t.target_amount === null ? null : Number(t.target_amount));
  const progressTone = (value: number) => value >= 80 ? "bg-targets" : value >= 50 ? "bg-warning" : "bg-destructive";
  return (
    <div className="space-y-2">
      {cp !== null && (
        <div>
          <div className="flex justify-between gap-2 text-xs"><span>Conversions {conv} / {t.target_conversions}</span><span className="font-semibold">{cp}%</span></div>
          <Progress value={Math.min(cp, 100)} indicatorClassName={progressTone(cp)} aria-label="Conversions progress" />
        </div>
      )}
      {ap !== null && (
        <div>
          <div className="flex justify-between gap-2 text-xs"><span className="min-w-0 truncate">Amount {rupees(amt)} / {rupees(t.target_amount)}</span><span className="shrink-0 font-semibold">{ap}%</span></div>
          <Progress value={Math.min(ap, 100)} indicatorClassName={progressTone(ap)} aria-label="Amount progress" />
        </div>
      )}
    </div>
  );
}

function TargetCard({ t, p, person, companyName, categoryName, setBy, onEdit, onDelete }: {
  t: Target; p?: TargetProgress; person?: TargetPerson; companyName?: string; categoryName?: string; setBy?: string; onEdit?: () => void; onDelete?: () => void;
}) {
  const left = daysLeft(t.end_date, todayISO());
  const active = t.status === "ACTIVE";
  return (
    <div className="flex min-w-0 flex-col gap-3 rounded-xl border border-targets/20 bg-targets/5 p-4 shadow-card">
      <div className="min-w-0 space-y-2">
        <div className="min-w-0">
          <p className="truncate font-semibold">{person?.full_name ?? "Unknown"} {person?.role && <span className="text-xs font-normal text-muted-foreground">· {TARGET_ROLE_LABELS[person.role] ?? person.role}</span>}</p>
          <p className="text-xs text-muted-foreground">{PERIOD_LABELS[t.period_type as Period]} · {t.start_date} to {t.end_date}</p>
        </div>
        <div className="flex flex-wrap gap-1.5">
          <Badge variant="outline" className={active ? "border-success/30 bg-success/10 text-success" : "border-border bg-muted text-muted-foreground"}>{active ? "Active" : "Closed"}</Badge>
          <Badge variant="outline" className="border-border bg-background text-muted-foreground">{targetKind(t) === "PERSONAL" ? "Personal" : "Assigned"}</Badge>
        </div>
      </div>
      <TargetBars t={t} p={p} />
      <div className="flex flex-wrap gap-x-3 gap-y-1 text-xs text-muted-foreground">
        <span>{active ? (left > 0 ? `${left} days left` : "Period ended") : "Closed"}</span>
        <span>{companyName ?? "All companies"}</span>
        <span>{categoryName ?? "All categories"}</span>
        {t.include_team && <span>Includes team's conversions</span>}
        {setBy && <span>Set by {setBy}</span>}
      </div>
      {t.notes && <p className="break-words text-sm">{t.notes}</p>}
      {(onEdit || onDelete) && (
        <div className="mt-auto flex flex-wrap gap-2">
          {onEdit && <Button variant="outline" size="sm" onClick={onEdit}>Edit</Button>}
          {onDelete && <Button variant="outline" size="sm" className="text-destructive" onClick={onDelete}><Trash2 className="size-4" /> Delete</Button>}
        </div>
      )}
    </div>
  );
}

type AssignProps = { uid: string; canSelf: boolean; pool: Assignee[]; companies: CompanyOption[] };

function TargetDialog({ target, people, lockedOwner, targets, companies, categories, assign, onClose }: {
  target: Target | null; people: TargetPerson[]; lockedOwner: string; targets: Target[];
  companies: CompanyOption[]; categories: CompanyOption[]; assign?: AssignProps; onClose: () => void;
}) {
  const qc = useQueryClient();
  const [f, setF] = useState(() => ({
    employee_id: target?.employee_id ?? lockedOwner,
    period_type: (target?.period_type ?? "MONTHLY") as Period,
    start_date: target?.start_date ?? todayISO().slice(0, 8) + "01",
    end_date: target?.end_date ?? periodEnd(todayISO().slice(0, 8) + "01", "MONTHLY"),
    target_conversions: target?.target_conversions?.toString() ?? "",
    target_amount: target?.target_amount?.toString() ?? "",
    partner_company_id: target?.partner_company_id ?? "",
    category_id: target?.category_id ?? "",
    include_team: target?.include_team ?? false,
    notes: target?.notes ?? "",
    status: target?.status ?? "ACTIVE",
  }));
  const set = (patch: Partial<typeof f>) => setF((x) => ({ ...x, ...patch }));
  const [a, setA] = useState(() => ({ mode: (assign?.canSelf ? "self" : "users") as AssignMode, role: "", company: "", picked: [] as string[], excluded: [] as string[] }));
  const setAssign = (patch: Partial<typeof a>) => setA((x) => ({ ...x, excluded: [], ...patch }));
  const [busy, setBusy] = useState(false);
  const [done, setDone] = useState<{ created: number; skipped: string[] } | null>(null);
  const bulk = !!assign && a.mode !== "self";
  const ownerId = assign ? (a.mode === "self" ? assign.uid : "") : f.employee_id;
  const conv = f.target_conversions ? Number(f.target_conversions) : null;
  const amt = f.target_amount ? Number(f.target_amount) : null;
  const scopeRow = { start_date: f.start_date, end_date: f.end_date, partner_company_id: f.partner_company_id || null, category_id: f.category_id || null, target_conversions: conv, target_amount: amt };
  const candidates = bulk && assign ? assignCandidates(assign.pool, a.mode, a) : [];
  const recipients = candidates.filter((p) => !a.excluded.includes(p.id));
  const role = people.find((p) => p.id === ownerId)?.role;
  const teamAllowed = bulk ? recipients.some((p) => p.role === "ado" || p.role === "manager") : role === "ado" || role === "manager";
  const dup = useMemo(() => !bulk && ownerId ? duplicateOf(targets, {
    id: target?.id, employee_id: ownerId, start_date: f.start_date, end_date: f.end_date,
    partner_company_id: f.partner_company_id || null, category_id: f.category_id || null,
  }) : undefined, [bulk, ownerId, f, targets, target]);

  const save = async () => {
    if (!bulk && !ownerId) return void toast.error("Choose a person");
    if (bulk && recipients.length === 0) return void toast.error("Choose at least one person");
    if (!f.start_date || !f.end_date || f.end_date < f.start_date) return void toast.error("End date must be on or after the start date");
    if (!(conv && conv > 0) && !(amt && amt > 0)) return void toast.error("Enter a conversion target, an amount target, or both");
    if ((conv !== null && (!Number.isInteger(conv) || conv < 0)) || (amt !== null && amt < 0)) return void toast.error("Targets must be positive numbers");
    const row = {
      employee_id: ownerId, period_type: f.period_type, start_date: f.start_date, end_date: f.end_date,
      target_conversions: conv, target_amount: amt, partner_company_id: f.partner_company_id || null, category_id: f.category_id || null,
      include_team: teamAllowed && f.include_team, notes: f.notes.trim() || null, status: f.status,
    };
    setBusy(true);
    if (bulk) {
      const { create, skipped } = splitRecipients(targets, recipients, scopeRow);
      const rows = create.map((p) => ({ ...row, employee_id: p.id, include_team: f.include_team && (p.role === "ado" || p.role === "manager") }));
      const { error } = rows.length ? await supabase.from("sales_targets").insert(rows) : { error: null };
      setBusy(false);
      if (error) return void toast.error(error.message);
      await qc.invalidateQueries({ queryKey: TARGETS_KEY });
      if (skipped.length) return void setDone({ created: create.length, skipped: skipped.map((p) => p.full_name) });
      toast.success(`${create.length} ${create.length === 1 ? "target" : "targets"} created`);
      return void onClose();
    }
    const { error } = target ? await supabase.from("sales_targets").update(row).eq("id", target.id) : await supabase.from("sales_targets").insert(row);
    setBusy(false);
    if (error) return void toast.error(error.message);
    toast.success(target ? "Target updated" : "Target created");
    await qc.invalidateQueries({ queryKey: TARGETS_KEY });
    onClose();
  };

  if (done) return (
    <Dialog open onOpenChange={(o) => !o && onClose()}>
      <DialogContent className="sm:max-w-md">
        <DialogHeader>
          <DialogTitle>{done.created} {done.created === 1 ? "target" : "targets"} created</DialogTitle>
          <DialogDescription>{done.skipped.length} skipped: they already have a target for this period.</DialogDescription>
        </DialogHeader>
        <ul className="max-h-60 space-y-1 overflow-y-auto rounded-md border p-2 text-sm" aria-label="Skipped people">
          {done.skipped.map((n, i) => <li key={i} className="truncate">{n}</li>)}
        </ul>
        <DialogFooter><Button onClick={onClose}>Close</Button></DialogFooter>
      </DialogContent>
    </Dialog>
  );

  return (
    <Dialog open onOpenChange={(o) => !o && onClose()}>
      <DialogContent className="max-h-[90dvh] overflow-y-auto sm:max-w-lg">
        <DialogHeader>
          <DialogTitle className="flex items-center gap-2"><TargetIcon className="size-4" /> {target ? "Edit target" : "New target"}</DialogTitle>
          <DialogDescription>Progress is counted from converted leads in the period.</DialogDescription>
        </DialogHeader>
        <div className="grid gap-3 sm:grid-cols-2">
          {assign ? (
            <>
              <div className="space-y-1 sm:col-span-2">
                <Label>Assign to</Label>
                <Select value={a.mode} onValueChange={(v) => setAssign({ mode: v as AssignMode })}>
                  <SelectTrigger aria-label="Assign to"><SelectValue /></SelectTrigger>
                  <SelectContent>
                    {assign.canSelf && <SelectItem value="self">Myself (personal)</SelectItem>}
                    <SelectItem value="users">Specific users</SelectItem>
                    <SelectItem value="role">By role</SelectItem>
                    <SelectItem value="all">Everyone</SelectItem>
                  </SelectContent>
                </Select>
              </div>
              {bulk && (
                <>
                  {a.mode === "role" && (
                    <div className="space-y-1">
                      <Label>Role</Label>
                      <Select value={a.role} onValueChange={(v) => setAssign({ role: v })}>
                        <SelectTrigger aria-label="Role"><SelectValue placeholder="Choose a role" /></SelectTrigger>
                        <SelectContent>{ASSIGN_ROLES.map((r) => <SelectItem key={r} value={r}>{TARGET_ROLE_LABELS[r]}</SelectItem>)}</SelectContent>
                      </Select>
                    </div>
                  )}
                  <div className={`space-y-1 ${a.mode === "role" ? "" : "sm:col-span-2"}`}>
                    <Label>People from company (optional)</Label>
                    <SearchSelect aria-label="People from company" value={a.company} onChange={(v) => setAssign({ company: v })} noneLabel="Any company"
                      options={assign.companies.map((c) => ({ value: c.id, label: c.name }))} />
                  </div>
                  {a.mode === "users" && (
                    <div className="space-y-1 sm:col-span-2">
                      <Label>Users</Label>
                      <MultiSearchSelect aria-label="Users" byRole selectAll value={a.picked} onChange={(v) => setAssign({ picked: v })} placeholder="Choose users"
                        options={assignPool(assign.pool, a.company).map((p) => ({ value: p.id, label: p.full_name }))} />
                    </div>
                  )}
                  <div className="space-y-1 sm:col-span-2">
                    <p className="text-sm font-medium" aria-live="polite">{recipients.length} {recipients.length === 1 ? "person" : "people"} will receive this target</p>
                    {candidates.length === 0 ? (
                      <p className="rounded-md border border-dashed p-3 text-sm text-muted-foreground">
                        {a.mode === "users" ? "Choose the users above." : a.mode === "role" && !a.role ? "Choose a role above." : "No eligible people for this choice."}
                      </p>
                    ) : (
                      <ul className="max-h-48 space-y-1 overflow-y-auto rounded-md border p-2" aria-label="People who will receive this target">
                        {candidates.map((p) => {
                          const has = hasSameTarget(targets, p.id, scopeRow);
                          return (
                            <li key={p.id}>
                              <label className="grid grid-cols-[auto_minmax(0,1fr)] items-start gap-2 text-sm">
                                <Checkbox className="mt-0.5" aria-label={p.full_name} checked={!a.excluded.includes(p.id)}
                                  onCheckedChange={(v) => setA((x) => ({ ...x, excluded: v === true ? x.excluded.filter((id) => id !== p.id) : [...x.excluded, p.id] }))} />
                                <span className="min-w-0">
                                  <span className="block truncate">{p.full_name}{p.role && <span className="text-xs text-muted-foreground"> · {TARGET_ROLE_LABELS[p.role] ?? p.role}</span>}</span>
                                  {has && <span className="block text-xs text-warning-foreground">Already has a target for this period: will be skipped</span>}
                                </span>
                              </label>
                            </li>
                          );
                        })}
                      </ul>
                    )}
                  </div>
                </>
              )}
            </>
          ) : (
            <div className="space-y-1 sm:col-span-2">
              <Label>Person</Label>
              <SearchSelect aria-label="Person" byRole disabled={!!target || !!lockedOwner} value={f.employee_id} onChange={(v) => set({ employee_id: v })} placeholder="Choose a person"
                options={people.map((p) => ({ value: p.id, label: p.full_name }))} />
            </div>
          )}
          <div className="space-y-1">
            <Label>Period type</Label>
            <Select value={f.period_type} onValueChange={(v) => set({ period_type: v as Period, end_date: periodEnd(f.start_date, v as Period) })}>
              <SelectTrigger aria-label="Period type"><SelectValue /></SelectTrigger>
              <SelectContent>{PERIODS.map((p) => <SelectItem key={p} value={p}>{PERIOD_LABELS[p]}</SelectItem>)}</SelectContent>
            </Select>
          </div>
          <div className="space-y-1">
            <Label htmlFor="t-start">Start date</Label>
            <Input id="t-start" type="date" value={f.start_date} onChange={(e) => set({ start_date: e.target.value, end_date: e.target.value ? periodEnd(e.target.value, f.period_type) : f.end_date })} />
          </div>
          <div className="space-y-1">
            <Label htmlFor="t-end">End date</Label>
            <Input id="t-end" type="date" value={f.end_date} onChange={(e) => set({ end_date: e.target.value })} />
          </div>
          <div className="space-y-1">
            <Label>Status</Label>
            <Select value={f.status} onValueChange={(v) => set({ status: v })}>
              <SelectTrigger aria-label="Status"><SelectValue /></SelectTrigger>
              <SelectContent><SelectItem value="ACTIVE">Active</SelectItem><SelectItem value="CLOSED">Closed</SelectItem></SelectContent>
            </Select>
          </div>
          <div className="space-y-1">
            <Label htmlFor="t-conv">Conversions target</Label>
            <Input id="t-conv" type="number" min={0} step={1} inputMode="numeric" value={f.target_conversions} onChange={(e) => set({ target_conversions: e.target.value })} />
          </div>
          <div className="space-y-1">
            <Label htmlFor="t-amt">Business amount target (₹)</Label>
            <Input id="t-amt" type="number" min={0} inputMode="decimal" value={f.target_amount} onChange={(e) => set({ target_amount: e.target.value })} />
          </div>
          <div className="space-y-1">
            <Label>Partner company</Label>
            <SearchSelect aria-label="Partner company" value={f.partner_company_id} onChange={(v) => set({ partner_company_id: v })} noneLabel="All companies"
              options={[{ value: "", label: "All companies" }, ...companies.filter((c) => c.active || c.id === f.partner_company_id).map((c) => ({ value: c.id, label: c.name }))]} />
          </div>
          <div className="space-y-1">
            <Label>Category</Label>
            <SearchSelect aria-label="Category" value={f.category_id} onChange={(v) => set({ category_id: v })} noneLabel="All categories"
              options={[{ value: "", label: "All categories" }, ...categories.filter((c) => c.active || c.id === f.category_id).map((c) => ({ value: c.id, label: c.name }))]} />
          </div>
          {teamAllowed && (
            <label className="flex items-start gap-2 text-sm sm:col-span-2">
              <Checkbox checked={f.include_team} onCheckedChange={(v) => set({ include_team: v === true })} className="mt-0.5" />
              <span>Include team's conversions<span className="block text-xs text-muted-foreground">{bulk ? "Applies to ADOs and WIFS Managers only: also counts their team's conversions." : role === "ado" ? "Also counts agents mapped under this ADO through active partner codes." : "Also counts everyone in this manager's reporting chain."}</span></span>
            </label>
          )}
          <div className="space-y-1 sm:col-span-2">
            <Label htmlFor="t-notes">Notes</Label>
            <Textarea id="t-notes" rows={2} value={f.notes} onChange={(e) => set({ notes: e.target.value })} />
          </div>
        </div>
        {dup && f.status === "ACTIVE" && (
          <p className="flex items-start gap-2 rounded-md border border-warning/30 bg-warning/10 p-2 text-sm text-warning-foreground">
            <AlertTriangle className="mt-0.5 size-4 shrink-0" /> This person already has an active target for the same period and scope. You can still save.
          </p>
        )}
        <DialogFooter>
          <Button variant="outline" onClick={onClose}>Cancel</Button>
          <Button onClick={save} disabled={busy}>{target ? "Save changes" : bulk ? `Create ${recipients.length} ${recipients.length === 1 ? "target" : "targets"}` : "Create target"}</Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}

/** Dashboard card: current active targets of the signed-in person; hidden when there are none. */
export function MyTargetCard() {
  const { user } = useAuth();
  const perms = usePermissions();
  const q = useTargets(perms.ready && perms.get("targets").view);
  const today = todayISO();
  const mine = (q.data?.targets ?? []).filter((t) => t.employee_id === user?.id && t.status === "ACTIVE" && t.start_date <= today && t.end_date >= today);
  if (!mine.length) return null;
  return (
    <div className="min-w-0 space-y-3 rounded-xl border border-targets/20 bg-targets/5 p-4 shadow-card">
      <p className="flex items-center gap-2 text-xs font-semibold uppercase tracking-wide text-muted-foreground"><TargetIcon className="size-4" /> My target</p>
      <div className="grid gap-4 md:grid-cols-2">
        {mine.map((t) => (
          <div key={t.id} className="min-w-0 space-y-2">
            <p className="text-xs text-muted-foreground">{PERIOD_LABELS[t.period_type as Period]} · {daysLeft(t.end_date, today)} days left</p>
            <TargetBars t={t} p={q.data?.progress[t.id]} />
          </div>
        ))}
      </div>
    </div>
  );
}
