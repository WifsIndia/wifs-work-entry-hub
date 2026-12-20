import { cleanup, render, screen } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { AuthProvider, useAuth, type AppRole } from "@/lib/auth";
import { roleOptions } from "@/lib/employment";

const state = vi.hoisted(() => ({ roles: [] as string[] }));
vi.mock("@/integrations/supabase/client", () => ({ supabase: {
  auth: {
    getSession: async () => ({ data: { session: { user: { id: "fixture" } } } }),
    onAuthStateChange: () => ({ data: { subscription: { unsubscribe: () => {} } } }),
  },
  from: (table: string) => ({ select: () => ({ eq: () => table === "profiles"
    ? { maybeSingle: async () => ({ data: null }) }
    : Promise.resolve({ data: state.roles.map((role) => ({ role })) }) }) }),
} }));
afterEach(cleanup);
function Probe() {
  const auth = useAuth();
  return <output aria-label="Resolved role">{auth.loading ? "loading" : auth.primaryRole}</output>;
}
const hierarchy: AppRole[] = ["super_admin", "admin", "hr", "manager", "ado", "agent", "employee", "company_manager"];
describe("assigned role identity", () => {
  it.each(hierarchy)("resolves sole %s without substituting Employee", async (role) => {
    state.roles = [role];
    render(<AuthProvider><Probe /></AuthProvider>);
    expect(await screen.findByText(role)).toBeInTheDocument();
  });
  it.each(hierarchy.slice(0, -1))("prefers %s over Company Manager regardless of row order", async (role) => {
    state.roles = ["company_manager", role];
    const view = render(<AuthProvider><Probe /></AuthProvider>);
    expect(await screen.findByText(role)).toBeInTheDocument();
    view.unmount();
    state.roles = [role, "company_manager"];
    render(<AuthProvider><Probe /></AuthProvider>);
    expect(await screen.findByText(role)).toBeInTheDocument();
  });
  it("offers Company Manager in default audience selectors without expanding explicit restricted lists", () => {
    expect(roleOptions().map((option) => option.value)).toEqual(hierarchy);
    expect(roleOptions(["employee", "agent"]).map((option) => option.value)).toEqual(["employee", "agent"]);
  });
});
