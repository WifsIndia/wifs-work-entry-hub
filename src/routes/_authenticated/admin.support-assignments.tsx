import { createFileRoute } from "@tanstack/react-router";
import { useQuery } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import { useAuth, type AppRole } from "@/lib/auth";
import { pageHead } from "@/lib/meta";
import { roleRank, ROLE_ORDER } from "@/lib/user-order";
import type { EmpRow } from "@/components/EmployeeEditDialog";
import { SupportAssignmentsManagement } from "@/components/SupportAssignmentsManagement";
import { Loading, PageHeader, RequireRole } from "@/components/AppShell";

export const Route = createFileRoute("/_authenticated/admin/support-assignments")({
  head: () => pageHead("Support Assignments", "View and manage support helpers for ADOs, Agents and Company Managers."),
  component: () => (
    <RequireRole roles={["super_admin", "admin"]}>
      <Page />
    </RequireRole>
  ),
});

type ProfileRow = Omit<EmpRow, "role">;
const PAGE_SIZE = 1000;

/** Reads every row of a table in pages, so large organisations are not cut off at the response cap. */
async function readAll<T>(page: (from: number, to: number) => PromiseLike<{ data: T[] | null; error: { message: string } | null }>): Promise<T[]> {
  const all: T[] = [];
  for (let from = 0; ; from += PAGE_SIZE) {
    const { data, error } = await page(from, from + PAGE_SIZE - 1);
    if (error) throw new Error(error.message);
    all.push(...(data ?? []));
    if ((data ?? []).length < PAGE_SIZE) return all;
  }
}

function Page() {
  const { hasRole } = useAuth();
  const canEdit = hasRole("admin");
  const q = useQuery({
    queryKey: ["support-assignment-people"],
    queryFn: async (): Promise<EmpRow[]> => {
      const [profiles, roles] = await Promise.all([
        readAll<ProfileRow>((from, to) => supabase
          .from("profiles")
          .select("id, full_name, email, username, phone, employee_code, designation, department_id, manager_id, joining_date, status")
          .is("deleted_at", null).order("full_name").order("id").range(from, to)),
        readAll<{ user_id: string; role: AppRole }>((from, to) => supabase
          .from("user_roles").select("user_id, role").order("user_id").order("role").range(from, to)),
      ]);
      // Highest-priority assigned role wins; unknown roles never outrank a known one.
      const roleOf = new Map<string, AppRole>();
      for (const row of roles) {
        if (!ROLE_ORDER.includes(row.role)) continue;
        const current = roleOf.get(row.user_id);
        if (!current || roleRank(row.role) < roleRank(current)) roleOf.set(row.user_id, row.role);
      }
      return profiles.map((profile) => ({ ...profile, role: roleOf.get(profile.id) ?? "employee" }));
    },
  });

  return (
    <div className="space-y-4">
      <PageHeader title="Support Assignments" description="Helpers assigned to ADOs, Agents and Company Managers, with their full history." />
      {q.isLoading ? <Loading /> : q.isError
        ? <p role="alert" className="text-sm text-destructive">Users could not be loaded. Refresh and try again.</p>
        : <SupportAssignmentsManagement people={q.data ?? []} canEdit={canEdit} />}
    </div>
  );
}
