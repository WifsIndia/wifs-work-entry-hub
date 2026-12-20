import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { cleanup, render, screen } from "@testing-library/react";
import type { ComponentType, ReactNode } from "react";
import { afterEach, describe, expect, it, vi } from "vitest";
import type { AppRole } from "@/lib/auth";
import { Route } from "@/routes/_authenticated/admin.employees";

const state = vi.hoisted(() => ({ roles: [] as string[] }));
vi.mock("@/lib/auth", () => ({ useAuth: () => ({ hasRole: () => true, user: { id: "viewer" } }) }));
vi.mock("@tanstack/react-start", () => ({ useServerFn: () => vi.fn() }));
vi.mock("@/lib/employees.functions", () => ({ createEmployee: vi.fn(), deleteEmployee: vi.fn(), updateCredentials: vi.fn() }));
vi.mock("@/components/BulkImport", () => ({ BulkImport: () => null }));
vi.mock("@/components/EmployeeEditDialog", () => ({ EmployeeEditDialog: () => null }));
vi.mock("@/components/EmployeeProfileDialog", () => ({ EmployeeProfileDialog: () => null }));
vi.mock("@/components/settings/shared", () => ({ ConfirmDelete: () => null }));
vi.mock("@/lib/permissions", () => ({ usePermission: () => ({ delete: false }) }));
vi.mock("@/components/AppShell", () => ({
  RequireRole: ({ children }: { children: ReactNode }) => children,
  RequireModule: ({ children }: { children: ReactNode }) => children,
  PageHeader: () => null, Loading: () => <span>Loading</span>, Empty: () => null, StatusPill: () => null,
}));
vi.mock("@/integrations/supabase/client", () => ({ supabase: {
  from: (table: string) => {
    const result = { data: table === "profiles"
      ? [{ id: "fixture", full_name: "Fixture", email: "fixture@example.test", status: "active" }]
      : table === "user_roles" ? state.roles.map((role) => ({ user_id: "fixture", role })) : [] };
    return { select: () => ({ ...Promise.resolve(result), then: Promise.resolve(result).then.bind(Promise.resolve(result)),
      is: () => ({ order: async () => result }), order: async () => result }) };
  },
} }));
// Exercise the real query and inspect its resolved role, not table markup.
vi.mock("@/components/ui/button", () => ({ Button: ({ children, onClick }: { children: ReactNode; onClick?: () => void }) => <button onClick={onClick}>{children}</button> }));
afterEach(cleanup);
const hierarchy: AppRole[] = ["super_admin", "admin", "hr", "manager", "ado", "agent", "employee", "company_manager"];
describe("Users query role resolution", () => {
  it.each(hierarchy)("selects %s as highest assigned role in either database row order", async (role) => {
    for (const roles of [[role, "company_manager"], ["company_manager", role]]) {
      state.roles = roles;
      const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
      const Page = Route.options.component as ComponentType;
      const view = render(<QueryClientProvider client={client}><Page /></QueryClientProvider>);
      await screen.findByRole("button", { name: /^Edit$/ });
      const data = client.getQueryData<{ people: { role: AppRole }[] }>(["employees"]);
      expect(data?.people[0]?.role).toBe(role);
      view.unmount();
      client.clear();
    }
  });
  it("does not let an unrecognized role outrank Admin", async () => {
    state.roles = ["unknown", "admin"];
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
    const Page = Route.options.component as ComponentType;
    render(<QueryClientProvider client={client}><Page /></QueryClientProvider>);
    await screen.findByRole("button", { name: /^Edit$/ });
    expect(client.getQueryData<{ people: { role: AppRole }[] }>(["employees"])?.people[0]?.role).toBe("admin");
    client.clear();
  });
});
