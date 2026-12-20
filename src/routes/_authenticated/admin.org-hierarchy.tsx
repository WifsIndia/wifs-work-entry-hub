import { createFileRoute } from "@tanstack/react-router";
import { useQuery } from "@tanstack/react-query";
import { useState } from "react";
import { supabase } from "@/integrations/supabase/client";
import type { AppRole } from "@/lib/auth";
import { pageHead } from "@/lib/meta";
import { roleRank, ROLE_ORDER } from "@/lib/user-order";
import type { OrgLink, OrgPerson } from "@/lib/org-hierarchy";
import { OrgHierarchyTree } from "@/components/OrgHierarchyTree";
import { SupportRelationshipsView } from "@/components/SupportRelationshipsView";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import { Loading, PageHeader, RequireRole } from "@/components/AppShell";

export const Route = createFileRoute("/_authenticated/admin/org-hierarchy")({
  head: () => pageHead("Organizational Hierarchy", "See who reports to whom across the WiFS organisation."),
  component: () => (
    <RequireRole roles={["super_admin", "admin"]}>
      <Page />
    </RequireRole>
  ),
});

const PAGE_SIZE = 1000;

/** Reads every row in pages, so large organisations are not cut off at the response cap. */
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
  const [view, setView] = useState("reporting");
  // Support data is read only once that view is first opened; both views then stay mounted and keep their state.
  const [supportOpened, setSupportOpened] = useState(false);
  // One cached load of the three existing sources; searching, filtering and expanding never re-query.
  const q = useQuery({
    queryKey: ["org-hierarchy"],
    staleTime: 60_000,
    queryFn: async (): Promise<{ people: OrgPerson[]; links: OrgLink[] }> => {
      const [profiles, roles, links] = await Promise.all([
        readAll<Omit<OrgPerson, "role">>((from, to) => supabase
          .from("profiles")
          .select("id, full_name, email, employee_code, designation, status, manager_id")
          .is("deleted_at", null).order("full_name").order("id").range(from, to)),
        readAll<{ user_id: string; role: AppRole }>((from, to) => supabase
          .from("user_roles").select("user_id, role").order("user_id").order("role").range(from, to)),
        readAll<OrgLink>((from, to) => supabase
          .from("employee_managers").select("employee_id, manager_id").order("employee_id").order("manager_id").range(from, to)),
      ]);
      // Highest-priority assigned role wins; unknown roles never outrank a known one.
      const roleOf = new Map<string, AppRole>();
      for (const row of roles) {
        if (!ROLE_ORDER.includes(row.role)) continue;
        const current = roleOf.get(row.user_id);
        if (!current || roleRank(row.role) < roleRank(current)) roleOf.set(row.user_id, row.role);
      }
      return { people: profiles.map((profile) => ({ ...profile, role: roleOf.get(profile.id) ?? "employee" })), links };
    },
  });

  return (
    <div className="space-y-4">
      <PageHeader title="Organizational Hierarchy" description="Reporting structure and support relationships across the organisation, shown separately." />
      {q.isLoading ? <Loading /> : q.isError || !q.data
        ? <p role="alert" className="text-sm text-destructive">The reporting structure could not be loaded. Refresh and try again.</p>
        : (
          <Tabs value={view} onValueChange={(next) => { setView(next); if (next === "support") setSupportOpened(true); }}>
            <TabsList>
              <TabsTrigger value="reporting">Reporting Hierarchy</TabsTrigger>
              <TabsTrigger value="support">Support Relationships</TabsTrigger>
            </TabsList>
            <TabsContent value="reporting" forceMount className="mt-4 data-[state=inactive]:hidden">
              <OrgHierarchyTree people={q.data.people} links={q.data.links} />
            </TabsContent>
            <TabsContent value="support" forceMount className="mt-4 data-[state=inactive]:hidden">
              {supportOpened && <SupportRelationshipsView people={q.data.people} />}
            </TabsContent>
          </Tabs>
        )}
    </div>
  );
}
