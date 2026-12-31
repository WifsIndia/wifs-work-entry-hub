import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import type { ComponentType } from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { AppRole } from "@/lib/auth";
import type { EmpRow } from "@/components/EmployeeEditDialog";
import { SupportAssignmentsManagement } from "@/components/SupportAssignmentsManagement";
import { Route } from "@/routes/_authenticated/admin.support-assignments";

const state = vi.hoisted(() => ({ roles: [] as string[], rpc: [] as { fn: string; args: Record<string, unknown> }[], tables: [] as string[] }));

vi.mock("@tanstack/react-router", async (original) => ({
  ...(await original<typeof import("@tanstack/react-router")>()),
  Link: ({ children }: { children: React.ReactNode }) => <a>{children}</a>,
}));
vi.mock("@/lib/auth", () => ({
  useAuth: () => ({
    roles: state.roles,
    hasRole: (...list: string[]) => state.roles.includes("super_admin") || list.some((role) => state.roles.includes(role)),
  }),
}));

const person = (id: string, full_name: string, role: AppRole): EmpRow => ({
  id, full_name, role, email: `${id}@example.test`, phone: null, employee_code: null, designation: null,
  department_id: null, manager_id: null, joining_date: null, status: "active",
});
const PEOPLE = [person("agent", "Asha Agent", "agent"), person("h1", "Hari Helper", "employee"), person("h2", "Meera Manager", "manager")];
const ACTIVE = [
  { id: "a1", subject_id: "agent", helper_id: "h1", is_primary: true, start_date: "2026-01-01", created_by: "x", created_at: "2026-01-01T00:00:00Z", reason: "r" },
  { id: "a2", subject_id: "agent", helper_id: "h2", is_primary: false, start_date: "2026-01-02", created_by: "x", created_at: "2026-01-02T00:00:00Z", reason: "r" },
];

vi.mock("@/integrations/supabase/client", () => ({ supabase: {
  rpc: async (fn: string, args: Record<string, unknown>) => { state.rpc.push({ fn, args }); return { data: "id", error: null }; },
  from: (table: string) => {
    state.tables.push(table);
    const rows = table === "support_assignments" ? ACTIVE
      : table === "profiles" ? PEOPLE.map(({ role: _role, ...rest }) => rest)
      : PEOPLE.map((p) => ({ user_id: p.id, role: p.role }));
    const chain: Record<string, unknown> = {};
    for (const method of ["select", "is", "order"]) chain[method] = () => chain;
    chain["range"] = async () => ({ data: rows, error: null });
    for (const write of ["insert", "update", "delete", "upsert"]) chain[write] = () => { throw new Error(`direct ${write} on ${table}`); };
    return chain;
  },
} }));

function mount(ui: React.ReactNode) {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(<QueryClientProvider client={client}>{ui}</QueryClientProvider>);
}

beforeEach(() => { state.rpc = []; state.tables = []; state.roles = ["admin"]; });
afterEach(cleanup);

describe("Admin Support Assignments", () => {
  it.each(["hr", "manager", "ado", "agent", "employee", "company_manager"])("denies the page to %s", async (role) => {
    state.roles = [role];
    const Page = Route.options.component as ComponentType;
    mount(<Page />);
    expect(screen.getByText("Access denied")).toBeTruthy();
    expect(screen.queryByRole("region", { name: "Support Assignments" })).toBeNull();
    expect(state.tables).toEqual([]);
  });

  it.each(["admin", "super_admin"])("opens the page with editing for %s", async (role) => {
    state.roles = [role];
    const Page = Route.options.component as ComponentType;
    mount(<Page />);
    expect(await screen.findByRole("button", { name: /Add helpers/ })).toBeTruthy();
  });

  it("shows helpers, roles and the primary marker but no change actions without edit rights", async () => {
    mount(<SupportAssignmentsManagement people={PEOPLE} canEdit={false} />);
    const row = (await screen.findByText("Asha Agent")).closest("tr") as HTMLElement;
    expect(within(row).getByText("Hari Helper")).toBeTruthy();
    expect(within(row).getByText("WIFS Manager")).toBeTruthy();
    expect(within(row).getAllByText("Primary")).toHaveLength(1);
    expect(within(row).getAllByText("Active")).toHaveLength(2);
    for (const name of [/Add helpers/, /Make primary/, /Remove/, /Reassign/]) expect(screen.queryByRole("button", { name })).toBeNull();
    expect(screen.getByRole("button", { name: /History/ })).toBeTruthy();
  });

  it("changes the primary helper only through the existing function, with an optional reason", async () => {
    mount(<SupportAssignmentsManagement people={PEOPLE} canEdit />);
    // Only the non-primary helper offers the action.
    fireEvent.click(await screen.findByRole("button", { name: /Make primary/ }));
    const dialog = await screen.findByRole("dialog");
    expect(within(dialog).getByText(/Hari Helper stays active as a regular helper/)).toBeTruthy();
    const confirm = within(dialog).getByRole("button", { name: /Make primary/ }) as HTMLButtonElement;
    expect(confirm.disabled).toBe(false);
    fireEvent.change(within(dialog).getByRole("textbox"), { target: { value: "  Workload change  " } });
    fireEvent.click(confirm);
    await waitFor(() => expect(state.rpc).toEqual([
      { fn: "wifs_support_change_primary", args: { _subject: "agent", _helper: "h2", _reason: "Workload change" } },
    ]));
  });

  it("saves the primary change with the reason left empty", async () => {
    mount(<SupportAssignmentsManagement people={PEOPLE} canEdit />);
    fireEvent.click(await screen.findByRole("button", { name: /Make primary/ }));
    const dialog = await screen.findByRole("dialog");
    fireEvent.click(within(dialog).getByRole("button", { name: /Make primary/ }));
    await waitFor(() => expect(state.rpc).toEqual([
      { fn: "wifs_support_change_primary", args: { _subject: "agent", _helper: "h2", _reason: "" } },
    ]));
  });

  it("lists the subjects each helper supports", async () => {
    mount(<SupportAssignmentsManagement people={PEOPLE} canEdit />);
    fireEvent.click(await screen.findByRole("button", { name: "By helper" }));
    const row = screen.getByText("Meera Manager").closest("tr") as HTMLElement;
    expect(within(row).getByText("Asha Agent")).toBeTruthy();
    fireEvent.click(within(row).getByRole("button", { name: /History/ }));
    await waitFor(() => expect(state.rpc).toEqual([
      { fn: "wifs_support_assignment_history", args: { _helper: "h2", _limit: 100, _offset: 0 } },
    ]));
  });
});
