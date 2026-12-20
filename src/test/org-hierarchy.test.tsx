import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import type { ComponentType, ReactNode } from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { AppRole } from "@/lib/auth";
import { OrgHierarchyTree } from "@/components/OrgHierarchyTree";
import { ancestorIds, buildOrgTree, matchingIds, visibleIds, type OrgLink, type OrgPerson } from "@/lib/org-hierarchy";
import { Route } from "@/routes/_authenticated/admin.org-hierarchy";

const state = vi.hoisted(() => ({ roles: [] as string[], tables: [] as string[] }));
vi.mock("@tanstack/react-router", async (original) => ({
  ...(await original<typeof import("@tanstack/react-router")>()),
  Link: ({ children }: { children: ReactNode }) => <a>{children}</a>,
}));
vi.mock("@/lib/auth", () => ({
  useAuth: () => ({ hasRole: (...list: string[]) => state.roles.includes("super_admin") || list.some((role) => state.roles.includes(role)) }),
}));

const person = (id: string, full_name: string, role: AppRole, manager_id: string | null): OrgPerson => ({
  id, full_name, role, manager_id, email: `${id}@example.test`, employee_code: `E-${id}`, designation: null, status: "active",
});
const PEOPLE = [
  person("sa", "Sara Super", "super_admin", null),
  person("ad", "Anil Admin", "admin", "sa"),
  person("ado", "Dev Ado", "ado", "ad"),
  person("agent", "Asha Agent", "agent", "ado"),
  person("mgr", "Meera Manager", "manager", "ad"),
  person("emp", "Esha Employee", "employee", "mgr"),
  person("loose", "Lata Loose", "employee", null),
];
// employee_managers repeats each primary link; Esha also reports to Anil as an additional manager.
const LINKS: OrgLink[] = [
  { employee_id: "ad", manager_id: "sa" }, { employee_id: "agent", manager_id: "ado" },
  { employee_id: "emp", manager_id: "mgr" }, { employee_id: "emp", manager_id: "ad" },
];

vi.mock("@/integrations/supabase/client", () => ({ supabase: {
  from: (table: string) => {
    state.tables.push(table);
    const rows = table === "profiles" ? PEOPLE.map(({ role: _role, ...rest }) => rest)
      : table === "user_roles" ? PEOPLE.map((p) => ({ user_id: p.id, role: p.role })) : LINKS;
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
beforeEach(() => { state.roles = ["admin"]; state.tables = []; });
afterEach(cleanup);

describe("reporting tree", () => {
  const tree = buildOrgTree(PEOPLE, LINKS);

  it("places an Agent under their ADO and follows the primary manager chain", () => {
    expect(tree.nodes.get("ado")?.reportIds).toEqual(["agent"]);
    expect(ancestorIds(tree, "agent")).toEqual(["ado", "ad", "sa"]);
  });

  it("gives each person exactly one place, with additional managers as separate links", () => {
    const placed = [...tree.rootIds, ...[...tree.nodes.values()].flatMap((node) => node.reportIds)];
    expect([...placed].sort()).toEqual(PEOPLE.map((p) => p.id).sort());
    expect(tree.nodes.get("emp")?.primaryManagerId).toBe("mgr");
    expect(tree.nodes.get("emp")?.additionalManagerIds).toEqual(["ad"]);
    expect(tree.nodes.get("ad")?.reportIds).toEqual(["mgr", "ado"]);
    expect(tree.nodes.get("ad")?.additionalReportIds).toEqual(["emp"]);
    // The repeated primary link is not counted as an additional manager.
    expect(tree.nodes.get("agent")?.additionalManagerIds).toEqual([]);
  });

  it("never invents a manager for someone without one", () => {
    expect(tree.rootIds).toEqual(["sa", "loose"]);
    expect(tree.nodes.get("loose")?.primaryManagerId).toBeNull();
    const orphan = buildOrgTree([person("x", "X", "agent", "gone")], []);
    expect(orphan.rootIds).toEqual(["x"]);
    expect(orphan.nodes.get("x")?.primaryManagerUnavailable).toBe(true);
  });

  it("stays finite when saved links form a loop", () => {
    const loop = buildOrgTree([person("a", "A", "employee", "b"), person("b", "B", "manager", "a")], []);
    expect(loop.rootIds).toHaveLength(1);
    const placed = [...loop.rootIds, ...[...loop.nodes.values()].flatMap((node) => node.reportIds)];
    expect(placed.sort()).toEqual(["a", "b"]);
  });

  it("filters by name, role and reporting manager, keeping the managers above each match", () => {
    expect(matchingIds(tree, { search: "", role: "", managerId: "" })).toBeNull();
    expect([...(matchingIds(tree, { search: "asha", role: "", managerId: "" }) ?? [])]).toEqual(["agent"]);
    expect([...(matchingIds(tree, { search: "", role: "ado", managerId: "" }) ?? [])]).toEqual(["ado"]);
    // Primary and additional reports of Anil Admin.
    const reports = matchingIds(tree, { search: "", role: "", managerId: "ad" }) ?? new Set<string>();
    expect([...reports].sort()).toEqual(["ado", "emp", "mgr"]);
    expect([...visibleIds(tree, new Set(["agent"]))].sort()).toEqual(["ad", "ado", "agent", "sa"]);
  });
});

describe("Organizational Hierarchy page", () => {
  it.each(["hr", "manager", "ado", "agent", "employee", "company_manager"])("denies the page to %s without loading data", (role) => {
    state.roles = [role];
    const Page = Route.options.component as ComponentType;
    mount(<Page />);
    expect(screen.getByText("Access denied")).toBeTruthy();
    expect(state.tables).toEqual([]);
  });

  it.each(["admin", "super_admin"])("shows the tree to %s from one load of the three existing sources", async (role) => {
    state.roles = [role];
    const Page = Route.options.component as ComponentType;
    mount(<Page />);
    expect(await screen.findByRole("tree")).toBeTruthy();
    expect([...state.tables].sort()).toEqual(["employee_managers", "profiles", "user_roles"]);
  });

  it("shows a multi-manager employee once, with the additional link marked, and finds them by search", () => {
    mount(<OrgHierarchyTree people={PEOPLE} links={LINKS} />);
    fireEvent.click(screen.getByRole("button", { name: "Expand all" }));
    expect(screen.getAllByRole("treeitem", { name: /Esha Employee/ })).toHaveLength(1);
    const esha = screen.getByRole("treeitem", { name: /Esha Employee/ });
    expect(within(esha).getByText("Meera Manager")).toBeTruthy();
    expect(within(esha).getByRole("button", { name: "Also reports to Anil Admin" })).toBeTruthy();
    const anil = document.getElementById("org-node-ad") as HTMLElement;
    expect(within(anil).getByText(/2 direct reports · 1 additional/)).toBeTruthy();

    fireEvent.change(screen.getByRole("textbox", { name: "Search by employee name" }), { target: { value: "asha" } });
    expect(screen.getAllByRole("treeitem").map((item) => item.getAttribute("aria-label"))).toEqual([
      "Sara Super, Super Admin", "Anil Admin, Admin", "Dev Ado, ADO", "Asha Agent, Agent",
    ]);
    fireEvent.click(screen.getByRole("button", { name: /Reset filters/ }));
    expect(screen.getByRole("treeitem", { name: /Lata Loose/ })).toBeTruthy();
  });
});
