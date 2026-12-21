import { createFileRoute, useNavigate } from "@tanstack/react-router";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { useServerFn } from "@tanstack/react-start";
import { useState } from "react";
import { toast } from "sonner";
import { Pencil, Plus } from "lucide-react";
import { Empty, Loading, PageHeader, RequireModule } from "@/components/AppShell";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Textarea } from "@/components/ui/textarea";
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from "@/components/ui/dialog";
import { Field, NativeSelect, tableCls, tdCls, thCls } from "@/components/settings/shared";
import { usePermission } from "@/lib/permissions";
import { pageHead } from "@/lib/meta";
import { formatDate } from "@/lib/format";
import { attachedCompanies, lockedCompanyId } from "@/lib/business";
import { AGENT_LEAD_STATUSES, agentLeadInput, agentLeadStatusLabel, filterAgentLeads, type AgentLead } from "@/lib/agent-leads";
import { getAgentLeads, saveAgentLead } from "@/lib/agent-leads.functions";

type Search = { q?: string; status?: string; company?: string };
export const Route = createFileRoute("/_authenticated/agent-leads")({
  validateSearch: (s: Record<string, unknown>): Search =>
    (["q", "status", "company"] as const).reduce<Search>((out, key) => (typeof s[key] === "string" && s[key] ? { ...out, [key]: s[key] } : out), {}),
  head: () => pageHead("Agent Leads", "People who could become WiFS agents, with status and follow-ups."),
  component: () => <RequireModule module="agent_leads"><Page /></RequireModule>,
});

type Data = Awaited<ReturnType<typeof getAgentLeads>>;

function Page() {
  const perm = usePermission("agent_leads");
  const { q = "", status = "", company = "" } = Route.useSearch();
  const navigate = useNavigate();
  const load = useServerFn(getAgentLeads);
  const leads = useQuery({ queryKey: ["agent-leads"], queryFn: () => load() });
  const [edit, setEdit] = useState<AgentLead | "new" | null>(null);
  const change = (next: Search) => navigate({ to: "/agent-leads", search: {
    ...(next.q ? { q: next.q } : {}), ...(next.status ? { status: next.status } : {}), ...(next.company ? { company: next.company } : {}),
  }, replace: true });
  const data = leads.data;
  const rows = filterAgentLeads(data?.rows ?? [], { q, status, company });
  const companyName = (id: string | null) => (id ? data?.companies.find((c) => c.id === id)?.name ?? "Company unavailable" : "—");

  return (
    <div className="mx-auto max-w-6xl space-y-4">
      <PageHeader title="Agent Leads" description="People who could become agents."
        action={perm.create && <Button onClick={() => setEdit("new")}><Plus className="size-4" /> New agent lead</Button>} />
      <div className="grid gap-2 sm:grid-cols-3">
        <Input aria-label="Search agent leads" placeholder="Search by name or mobile" value={q} onChange={(e) => change({ q: e.target.value, status, company })} />
        <NativeSelect aria-label="Filter by status" value={status} onChange={(e) => change({ q, status: e.target.value, company })}>
          <option value="">All statuses</option>
          {AGENT_LEAD_STATUSES.map(([key, text]) => <option key={key} value={key}>{text}</option>)}
        </NativeSelect>
        <NativeSelect aria-label="Filter by company" value={company} onChange={(e) => change({ q, status, company: e.target.value })}>
          <option value="">All companies</option>
          {(data?.companies ?? []).filter((c) => data?.rows.some((r) => r.company_id === c.id) || c.id === company).map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
        </NativeSelect>
      </div>
      <div className="rounded-xl border border-border bg-card">
        {leads.isLoading ? <Loading /> : leads.isError ? <Empty>Could not load agent leads. Please try again.</Empty>
          : !rows.length ? <Empty>{data?.rows.length ? "No agent leads match these filters." : "No agent leads yet."}</Empty> : (
          <div className="overflow-x-auto">
            <table className={tableCls}>
              <thead><tr>
                <th className={thCls}>Name</th><th className={thCls}>Mobile</th><th className={thCls}>City</th><th className={thCls}>Company</th>
                <th className={thCls}>Status</th><th className={thCls}>Next follow-up</th>{perm.edit && <th className={thCls}><span className="sr-only">Actions</span></th>}
              </tr></thead>
              <tbody>
                {rows.map((r) => (
                  <tr key={r.id}>
                    <td className={tdCls}><p className="font-medium">{r.full_name}</p>{r.current_occupation && <p className="text-xs text-muted-foreground">{r.current_occupation}</p>}</td>
                    <td className={tdCls + " whitespace-nowrap"}>{r.mobile}</td>
                    <td className={tdCls}>{r.city ?? "—"}</td>
                    <td className={tdCls}>{companyName(r.company_id)}</td>
                    <td className={tdCls}><span className="inline-flex whitespace-nowrap rounded-full border border-border bg-muted px-2.5 py-0.5 text-xs font-semibold">{agentLeadStatusLabel(r.status)}</span></td>
                    <td className={tdCls + " whitespace-nowrap"}>{r.next_follow_up ? formatDate(r.next_follow_up) : "—"}</td>
                    {perm.edit && <td className={tdCls + " text-right"}><Button variant="outline" size="sm" aria-label={`Edit ${r.full_name}`} onClick={() => setEdit(r)}><Pencil className="size-4" /> Edit</Button></td>}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </div>
      {edit && data && (edit === "new" ? perm.create : perm.edit) && <Editor data={data} lead={edit === "new" ? null : edit} onClose={() => setEdit(null)} />}
    </div>
  );
}

function Editor({ data, lead, onClose }: { data: Data; lead: AgentLead | null; onClose: () => void }) {
  const qc = useQueryClient();
  const save = useServerFn(saveAgentLead);
  // Same company rule as the lead form: one attached company is preselected and locked.
  const onlyCompany = lockedCompanyId(data.companies, data.companyScope);
  const startCompany = lead ? lead.company_id ?? "" : onlyCompany;
  const companyLocked = !!onlyCompany && startCompany === onlyCompany;
  const [f, setF] = useState({
    full_name: lead?.full_name ?? "", mobile: lead?.mobile ?? "", email: lead?.email ?? "", city: lead?.city ?? "",
    current_occupation: lead?.current_occupation ?? "", experience: lead?.experience ?? "", company_id: startCompany,
    lead_source: lead?.lead_source ?? "", notes: lead?.notes ?? "", next_follow_up: lead?.next_follow_up ?? "", status: lead?.status ?? "new",
  });
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const set = (patch: Partial<typeof f>) => setF({ ...f, ...patch });
  const sources = data.sources.filter((s) => s.active || s.code === lead?.lead_source);
  const submit = async () => {
    const parsed = agentLeadInput.safeParse({ ...f, ...(lead ? { id: lead.id } : {}) });
    if (!parsed.success) return setError(parsed.error.issues[0]?.message ?? "Check the details and try again.");
    setBusy(true); setError("");
    try {
      await save({ data: parsed.data });
      await qc.invalidateQueries({ queryKey: ["agent-leads"] });
      toast.success(lead ? "Agent lead updated" : "Agent lead added");
      onClose();
    } catch (e) { setError(e instanceof Error ? e.message : "Could not save. Please try again."); }
    finally { setBusy(false); }
  };
  return (
    <Dialog open onOpenChange={(open) => !open && onClose()}>
      <DialogContent className="max-h-[90vh] max-w-2xl overflow-y-auto">
        <DialogHeader><DialogTitle>{lead ? "Edit agent lead" : "New agent lead"}</DialogTitle><DialogDescription>Name and mobile are required. All other fields are optional.</DialogDescription></DialogHeader>
        <div className="grid gap-3 sm:grid-cols-2">
          <Field label="Full name *"><Input aria-label="Full name" value={f.full_name} maxLength={120} onChange={(e) => set({ full_name: e.target.value })} /></Field>
          <Field label="Mobile *"><Input aria-label="Mobile" inputMode="tel" value={f.mobile} maxLength={40} onChange={(e) => set({ mobile: e.target.value })} /></Field>
          <Field label="Email"><Input aria-label="Email" type="email" value={f.email} maxLength={255} onChange={(e) => set({ email: e.target.value })} /></Field>
          <Field label="City"><Input aria-label="City" value={f.city} maxLength={120} onChange={(e) => set({ city: e.target.value })} /></Field>
          <Field label="Current occupation"><Input aria-label="Current occupation" value={f.current_occupation} maxLength={200} onChange={(e) => set({ current_occupation: e.target.value })} /></Field>
          <Field label="Experience"><Input aria-label="Experience" value={f.experience} maxLength={200} placeholder="e.g. 3 years in sales" onChange={(e) => set({ experience: e.target.value })} /></Field>
          <Field label="Company interested in">
            <NativeSelect aria-label="Company interested in" value={f.company_id} disabled={companyLocked} onChange={(e) => set({ company_id: e.target.value })}>
              {!companyLocked && <option value="">Not decided</option>}
              {attachedCompanies(data.companies, data.companyScope, lead?.company_id ?? "").map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
            </NativeSelect>
          </Field>
          <Field label="Lead source">
            <NativeSelect aria-label="Lead source" value={f.lead_source} onChange={(e) => set({ lead_source: e.target.value })}>
              <option value="">Not specified</option>
              {lead?.lead_source && !sources.some((s) => s.code === lead.lead_source) && <option value={lead.lead_source}>{lead.lead_source}</option>}
              {sources.map((s) => <option key={s.code} value={s.code}>{s.label}</option>)}
            </NativeSelect>
          </Field>
          <Field label="Status">
            <NativeSelect aria-label="Status" value={f.status} onChange={(e) => set({ status: e.target.value })}>
              {AGENT_LEAD_STATUSES.map(([key, text]) => <option key={key} value={key}>{text}</option>)}
            </NativeSelect>
          </Field>
          <Field label="Next follow-up"><Input aria-label="Next follow-up" type="date" value={f.next_follow_up} onChange={(e) => set({ next_follow_up: e.target.value })} /></Field>
          <Field label="Notes" className="sm:col-span-2"><Textarea aria-label="Notes" value={f.notes} maxLength={5000} onChange={(e) => set({ notes: e.target.value })} /></Field>
        </div>
        {error && <p role="alert" className="text-sm text-destructive">{error}</p>}
        <DialogFooter>
          <Button variant="outline" onClick={onClose}>Cancel</Button>
          <Button onClick={submit} disabled={busy}>{lead ? "Save agent lead" : "Add agent lead"}</Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}
