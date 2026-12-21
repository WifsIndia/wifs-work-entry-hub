import { useState } from "react";
import { Link } from "@tanstack/react-router";
import { useServerFn } from "@tanstack/react-start";
import { Plus } from "lucide-react";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Switch } from "@/components/ui/switch";
import { SearchSelect } from "@/components/ui/search-select";
import { Dialog, DialogContent, DialogHeader, DialogTitle, DialogDescription } from "@/components/ui/dialog";
import { Table, TableHeader, TableBody, TableRow, TableHead, TableCell } from "@/components/ui/table";
import { Empty } from "@/components/AppShell";
import { GENDERS, type Customer } from "@/lib/business";
import { RELATIONSHIPS, familyMemberInput, familyOf, nextBirthday } from "@/lib/customer-family";
import { addFamilyMember, removeFamilyMember } from "@/lib/business.functions";
import type { BusinessData } from "@/lib/business.queries";
import { usePermission } from "@/lib/permissions";
import { formatDate, todayISO } from "@/lib/format";
import { Field, message, selectClass, useRefresh } from "./Editors";

const day = (value: string | null) => (value ? formatDate(value) : null);

/** Personal details card on the customer page. Shown only with Customer Family > View. */
export function PersonalDetails({ customer }: { customer: Customer }) {
  const today = todayISO();
  const rows: [string, string | null][] = [
    ["Date of birth", day(customer.date_of_birth)], ["Next birthday", day(nextBirthday(customer.date_of_birth, today))],
    ["Gender", customer.gender], ["Marital status", customer.marital_status],
    ["Wedding anniversary", day(customer.wedding_anniversary)], ["Next anniversary", day(nextBirthday(customer.wedding_anniversary, today))],
    ["Occupation", customer.occupation], ["Address", customer.address],
  ];
  return <section className="mb-6 rounded-lg border border-border bg-card p-4"><h2 className="text-lg font-semibold">Personal details</h2>
    <dl className="mt-3 grid gap-4 sm:grid-cols-2 lg:grid-cols-4">{rows.map(([k, v]) => <div key={k}><dt className="text-xs uppercase text-muted-foreground">{k}</dt><dd className="whitespace-pre-wrap break-words text-sm">{v || "—"}</dd></div>)}</dl>
  </section>;
}

/** Everyone in the customer's family, with add and remove for roles the matrix allows. */
export function FamilySection({ customer, data }: { customer: Customer; data: BusinessData }) {
  const perm = usePermission("customer_family");
  const [add, setAdd] = useState(false);
  const remove = useServerFn(removeFamilyMember); const refresh = useRefresh();
  const family = familyOf(customer, data.customers, data.familyLinks);
  const today = todayISO();
  return <section className="mb-6"><div className="mb-3 flex flex-wrap items-center justify-between gap-3"><h2 className="text-lg font-semibold">Family</h2>{perm.create && <Button variant="outline" onClick={() => setAdd(true)}><Plus />Add family member</Button>}</div>
    {!family.length ? <Empty>No family members added yet.</Empty> : <div className="overflow-x-auto"><Table><TableHeader><TableRow>{["Name", "Relationship", "Date of birth", "Next birthday", ""].map((h) => <TableHead key={h}>{h}</TableHead>)}</TableRow></TableHeader><TableBody>{family.map(({ person, link, relation }) => <TableRow key={person.id}>
      <TableCell>{person.id === customer.id ? <span className="font-semibold">{person.full_name} <span className="font-normal text-muted-foreground">(this customer)</span></span> : <Link className="font-semibold text-primary hover:underline" to="/customers/$customerId" params={{ customerId: person.id }}>{person.full_name}</Link>}</TableCell>
      <TableCell>{relation}</TableCell><TableCell>{day(person.date_of_birth) ?? "—"}</TableCell><TableCell>{day(nextBirthday(person.date_of_birth, today)) ?? "—"}</TableCell>
      <TableCell className="text-right">{perm.delete && link && <Button variant="ghost" size="sm" className="text-destructive" onClick={async () => { if (!window.confirm(`Remove ${person.full_name} from this family? The customer record is kept.`)) return; try { await remove({ data: { id: link.id } }); await refresh(); } catch (e) { toast.error(message(e)); } }}>Remove from family</Button>}</TableCell>
    </TableRow>)}</TableBody></Table></div>}
    {add && <FamilyMemberDialog customer={customer} data={data} onClose={() => setAdd(false)} />}
  </section>;
}

function FamilyMemberDialog({ customer, data, onClose }: { customer: Customer; data: BusinessData; onClose: () => void }) {
  const [existing, setExisting] = useState(false);
  const [f, setF] = useState({ full_name: "", primary_mobile: customer.primary_mobile, relationship: "Spouse", date_of_birth: "", gender: "", member_id: "" });
  const [error, setError] = useState(""); const [saving, setSaving] = useState(false);
  const save = useServerFn(addFamilyMember); const refresh = useRefresh();
  const linked = new Set(data.familyLinks.filter((l) => l.customer_id === customer.id).map((l) => l.member_id));
  const options = data.customers.filter((c) => c.id !== customer.id && !linked.has(c.id)).map((c) => ({ value: c.id, label: c.full_name, hint: `${c.customer_code} · ${c.primary_mobile}` }));
  const submit = async () => {
    const parsed = familyMemberInput.safeParse(existing
      ? { customer_id: customer.id, relationship: f.relationship, member_id: f.member_id || undefined }
      : { customer_id: customer.id, relationship: f.relationship, full_name: f.full_name, primary_mobile: f.primary_mobile, date_of_birth: f.date_of_birth, gender: f.gender });
    if (existing && !f.member_id) return setError("Choose the customer to link.");
    if (!parsed.success) return setError(parsed.error.issues[0]?.message ?? "Check the family member details");
    setSaving(true);
    try { await save({ data: parsed.data }); await refresh(); onClose(); } catch (e) { setError(message(e)); setSaving(false); }
  };
  return <Dialog open onOpenChange={(open) => !open && onClose()}><DialogContent><DialogHeader><DialogTitle>Add family member</DialogTitle><DialogDescription>Family of {customer.full_name} · {customer.customer_code}</DialogDescription></DialogHeader>
    <label className="flex items-center gap-2 text-sm"><Switch checked={existing} onCheckedChange={(v) => { setExisting(v); setError(""); }} /> Link an existing customer</label>
    <div className="grid gap-3 sm:grid-cols-2">
      {existing ? <div className="sm:col-span-2"><Field title="Customer *">{() => <SearchSelect aria-label="Customer" placeholder="Choose a customer" value={f.member_id} onChange={(v) => setF({ ...f, member_id: v })} options={options} />}</Field></div> : <>
        <Field title="Full name *">{(id) => <Input id={id} value={f.full_name} maxLength={120} onChange={(e) => setF({ ...f, full_name: e.target.value })} />}</Field>
        <Field title="Mobile">{(id) => <Input id={id} inputMode="tel" value={f.primary_mobile} maxLength={40} onChange={(e) => setF({ ...f, primary_mobile: e.target.value })} />}</Field>
      </>}
      <Field title="Relationship">{(id) => <select id={id} className={selectClass} value={f.relationship} onChange={(e) => setF({ ...f, relationship: e.target.value })}>{RELATIONSHIPS.map((r) => <option key={r} value={r}>{r}</option>)}</select>}</Field>
      {!existing && <>
        <Field title="Date of birth">{(id) => <Input id={id} type="date" value={f.date_of_birth} onChange={(e) => setF({ ...f, date_of_birth: e.target.value })} />}</Field>
        <Field title="Gender">{(id) => <select id={id} className={selectClass} value={f.gender} onChange={(e) => setF({ ...f, gender: e.target.value })}><option value="">Not specified</option>{GENDERS.map((g) => <option key={g} value={g}>{g}</option>)}</select>}</Field>
      </>}
    </div>
    {error && <p role="alert" className="text-sm text-destructive">{error}</p>}
    <Button disabled={saving} onClick={submit}>Save family member</Button>
  </DialogContent></Dialog>;
}
