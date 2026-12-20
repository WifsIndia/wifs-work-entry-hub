import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import type { ComponentType, ReactNode } from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { AppRole } from "@/lib/auth";
import { SupportRelationshipsView } from "@/components/SupportRelationshipsView";
import { buildSupportMap, helperCards, NO_SUPPORT_FILTERS, subjectCards, type SupportPerson, type SupportRow } from "@/lib/support-relationships";
import { Route } from "@/routes/_authenticated/admin.org-hierarchy";

const state = vi.hoisted(() => ({ roles: [] as string[], tables: [] as string[], rpc: [] as { fn: string; args: Record<string, unknown> }[] }));
vi.mock("@tanstack/react-router", async (original) => ({
  ...(await original<typeof import("@tanstack/react-router")>()),
  Link: ({ children }: { children: ReactNode }) => <a>{children}</a>,
}));
vi.mock("@/lib/auth", () => ({
  useAuth: () => ({ hasRole: (...list: string[]) => state.roles.includes("super_admin") || list.some((role) => state.roles.includes(role)) }),
}));

const person = (id: string, full_name: string, role: AppRole): SupportPerson => ({ id, full_name, role, email: `${id}@example.test` });
const PEOPLE = [
  person("admin", "Anil Admin", "admin"), person("ado", "Dev Ado", "ado"), person("agent", "Asha Agent", "agent"),
  person("cm", "Chitra Company", "company_manager"), person("emp", "Esha Employee", "employee"), person("mgr", "Meera Manager", "manager"),
];
const row = (id: string, subject_id: string, helper_id: string, is_primary: boolean): SupportRow => ({ id, subject_id, helper_id, is_primary, start_date: "2026-12-01" });
// Asha: Esha + Meera (primary). Dev: Esha + Chitra. Chitra (also a subject) has no helper.
const ROWS = [row("r1", "agent", "emp", false), row("r2", "agent", "mgr", true), row("r3", "ado", "emp", false), row("r4", "ado", "cm", false)];
const FULL = ROWS.map((r) => ({ ...r, reason: "Initial setup", created_by: "admin", created_at: "2026-12-01T00:00:00Z", end_date: null, end_reason: null, ended_by: null }));
const CLOSED = { ...FULL[0], id: "r0", helper_id: "cm", is_primary: true, end_date: "2026-12-01", end_reason: "Workload change", ended_by: "admin" };

vi.mock("@/integrations/supabase/client", () => ({ supabase: {
  rpc: async (fn: string, args: Record<string, unknown>) => {
    state.rpc.push({ fn, args });
    const mine = FULL.filter((r) => (args["_subject"] ? r.subject_id === args["_subject"] : r.helper_id === args["_helper"]));
    return { data: fn === "wifs_support_assignment_history" ? [...mine, CLOSED] : mine, error: null };
  },
  from: (table: string) => {
    state.tables.push(table);
    const rows = table === "support_assignments" ? ROWS
      : table === "profiles" ? PEOPLE.map(({ role: _role, ...rest }) => ({ ...rest, employee_code: null, designation: null, status: "active", manager_id: null }))
      : table === "user_roles" ? PEOPLE.map((p) => ({ user_id: p.id, role: p.role })) : [];
    const chain: Record<string, unknown> = {};
    for (const method of ["select", "is", "order"]) chain[method] = () => chain;
    chain["range"] = async () => ({ data: rows, error: null });
    for (const write of ["insert", "update", "delete", "upsert"]) chain[write] = () => { throw new Error(`direct ${write} on ${table}`); };
    return chain;
  },
} }));

function mount(ui: ReactNode) {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(<QueryClientProvider client={client}>{ui}</QueryClientProvider>);
}
beforeEach(() => { state.roles = ["admin"]; state.tables = []; state.rpc = []; });
afterEach(cleanup);
const names = (cards: { person: SupportPerson }[]) => cards.map((card) => card.person.full_name);

describe("support relationship map", () => {
  const map = buildSupportMap(PEOPLE, ROWS);

  it("lists every ADO, Agent and Company Manager as a subject, including one with zero helpers", () => {
    const cards = subjectCards(map, NO_SUPPORT_FILTERS);
    expect(names(cards)).toEqual(["Asha Agent", "Chitra Company", "Dev Ado"]);
    expect(cards.map((card) => card.edges.length)).toEqual([2, 0, 2]);
    expect(names(subjectCards(map, { ...NO_SUPPORT_FILTERS, onlyWithHelpers: true }))).toEqual(["Asha Agent", "Dev Ado"]);
  });

  it("puts the single primary helper first and lets one helper support several subjects", () => {
    const asha = map.bySubject.get("agent") ?? [];
    expect(asha.map((edge) => [edge.helperId, edge.isPrimary])).toEqual([["mgr", true], ["emp", false]]);
    expect((map.byHelper.get("emp") ?? []).map((edge) => edge.subjectId)).toEqual(["agent", "ado"]);
    expect(names(helperCards(map, NO_SUPPORT_FILTERS))).toEqual(["Chitra Company", "Esha Employee", "Meera Manager"]);
  });

  it("shows each active relationship only once", () => {
    const doubled = buildSupportMap(PEOPLE, [...ROWS, ROWS[0] as SupportRow, row("dup", "agent", "emp", false)]);
    expect(doubled.total).toBe(4);
    expect(doubled.bySubject.get("agent")).toHaveLength(2);
  });

  it("filters by name, subject role and helper role", () => {
    expect(names(subjectCards(map, { ...NO_SUPPORT_FILTERS, subjectRole: "ado" }))).toEqual(["Dev Ado"]);
    expect(names(subjectCards(map, { ...NO_SUPPORT_FILTERS, helperRole: "manager" }))).toEqual(["Asha Agent"]);
    expect(names(subjectCards(map, { ...NO_SUPPORT_FILTERS, search: "chitra" }))).toEqual(["Chitra Company", "Dev Ado"]);
    expect(names(helperCards(map, { ...NO_SUPPORT_FILTERS, subjectRole: "agent" }))).toEqual(["Esha Employee", "Meera Manager"]);
    expect(names(helperCards(map, { ...NO_SUPPORT_FILTERS, helperRole: "company_manager" }))).toEqual(["Chitra Company"]);
  });
});

describe("Support Relationships view", () => {
  it("keeps the reporting tree as the first view and reads support data only when its tab is opened", async () => {
    const Page = Route.options.component as ComponentType;
    mount(<Page />);
    expect(await screen.findByRole("tree")).toBeTruthy();
    expect(state.tables).not.toContain("support_assignments");
    fireEvent.mouseDown(screen.getByRole("tab", { name: "Support Relationships" }), { button: 0 });
    expect(await screen.findByRole("listitem", { name: "Asha Agent, Agent" })).toBeTruthy();
    fireEvent.mouseDown(screen.getByRole("tab", { name: "Reporting Hierarchy" }), { button: 0 });
    fireEvent.mouseDown(screen.getByRole("tab", { name: "Support Relationships" }), { button: 0 });
    // Switching back and forth reuses what was loaded.
    expect(state.tables.filter((table) => table === "support_assignments")).toHaveLength(1);
    expect(state.tables.filter((table) => table === "profiles")).toHaveLength(1);
  });

  it("refreshes active support data when the view is reopened without waiting for the cache to expire", async () => {
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
    const first = render(<QueryClientProvider client={client}><SupportRelationshipsView people={PEOPLE} /></QueryClientProvider>);
    expect(await screen.findByRole("listitem", { name: "Asha Agent, Agent" })).toBeTruthy();
    first.unmount();

    render(<QueryClientProvider client={client}><SupportRelationshipsView people={PEOPLE} /></QueryClientProvider>);
    expect(await screen.findByRole("listitem", { name: "Asha Agent, Agent" })).toBeTruthy();
    expect(state.tables.filter((table) => table === "support_assignments")).toHaveLength(2);
  });

  it("is read-only: filtering and switching views fetch once and offer no change action", async () => {
    mount(<SupportRelationshipsView people={PEOPLE} />);
    const asha = await screen.findByRole("listitem", { name: "Asha Agent, Agent" });
    expect(within(asha).getByText("2 active helpers")).toBeTruthy();
    expect(within(asha).getAllByText("Primary")).toHaveLength(1);
    expect(within(asha).getByText("WIFS Manager")).toBeTruthy();
    expect(within(screen.getByRole("listitem", { name: "Chitra Company, Company Manager" })).getByText("No active helpers")).toBeTruthy();

    fireEvent.click(screen.getByRole("switch", { name: "Only subjects with active helpers" }));
    expect(screen.queryByRole("listitem", { name: "Chitra Company, Company Manager" })).toBeNull();
    fireEvent.change(screen.getByRole("textbox", { name: "Search by employee name" }), { target: { value: "dev" } });
    expect(screen.queryByRole("listitem", { name: "Asha Agent, Agent" })).toBeNull();
    fireEvent.click(screen.getByRole("button", { name: /Reset filters/ }));

    fireEvent.click(screen.getByRole("button", { name: "By helper" }));
    const esha = screen.getByRole("listitem", { name: "Esha Employee, Employee" });
    expect(within(esha).getByText("Supports 2 subjects")).toBeTruthy();
    expect(within(esha).getByText("Asha Agent")).toBeTruthy();
    expect(within(esha).getByText("Dev Ado")).toBeTruthy();

    expect(state.tables).toEqual(["support_assignments"]);
    expect(state.rpc).toEqual([]);
    for (const name of [/add/i, /remove/i, /reassign/i, /make primary/i]) expect(screen.queryByRole("button", { name })).toBeNull();
  });

  it("keeps assignment history available from the By helper view", async () => {
    mount(<SupportRelationshipsView people={PEOPLE} />);
    expect(await screen.findByRole("listitem", { name: "Asha Agent, Agent" })).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "By helper" }));
    const esha = screen.getByRole("listitem", { name: "Esha Employee, Employee" });
    fireEvent.click(within(esha).getByRole("button", { name: /Details/ }));
    const dialog = await screen.findByRole("dialog");
    expect(await within(dialog).findByRole("region", { name: "Assignment history" })).toBeTruthy();
    await waitFor(() => expect(state.rpc.map((call) => call.fn).sort()).toEqual(["wifs_support_active_subjects", "wifs_support_assignment_history"]));
    expect(state.rpc.every((call) => call.args["_helper"] === "emp")).toBe(true);
  });

  it("shows active and closed history through the existing read functions only", async () => {
    mount(<SupportRelationshipsView people={PEOPLE} />);
    const asha = await screen.findByRole("listitem", { name: "Asha Agent, Agent" });
    fireEvent.click(within(asha).getByRole("button", { name: /Details/ }));
    const dialog = await screen.findByRole("dialog");
    const history = await within(dialog).findByRole("region", { name: "Assignment history" });
    await waitFor(() => expect(within(history).getAllByText("Closed")).toHaveLength(1));
    expect(within(history).getAllByText("Active")).toHaveLength(2);
    expect(within(history).getByText("Chitra Company (Company Manager)")).toBeTruthy();
    expect(within(history).getByText("Anil Admin — Workload change")).toBeTruthy();
    expect(state.rpc.map((call) => call.fn).sort()).toEqual(["wifs_support_active_helpers", "wifs_support_assignment_history"]);
    expect(state.rpc.every((call) => call.args["_subject"] === "agent")).toBe(true);
  });
});
