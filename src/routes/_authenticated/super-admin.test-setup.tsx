import { createFileRoute } from "@tanstack/react-router";
import { useMutation } from "@tanstack/react-query";
import { useServerFn } from "@tanstack/react-start";
import { useState } from "react";
import { toast } from "sonner";
import { supabase } from "@/integrations/supabase/client";
import { createEmployee } from "@/lib/employees.functions";
import { ROLE_LABELS } from "@/lib/employment";
import { pageHead } from "@/lib/meta";
import {
  createTestSetupUsers,
  parseTestSetupCsv,
} from "@/lib/test-setup";
import { PageHeader, RequireRole } from "@/components/AppShell";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";

export const Route = createFileRoute("/_authenticated/super-admin/test-setup")({
  head: () => pageHead("Test data setup", "Create WiFS users from a pasted CSV list."),
  component: () => (
    <RequireRole roles={["super_admin"]}>
      <TestSetupPage />
    </RequireRole>
  ),
});

function TestSetupPage() {
  const create = useServerFn(createEmployee);
  const [csv, setCsv] = useState("");
  const mutation = useMutation({
    mutationFn: async (text: string) => {
      const rows = parseTestSetupCsv(text);
      const { data, error } = await supabase.from("profiles").select("email,username");
      if (error) throw new Error("Could not check existing users.");
      const emails = new Set((data ?? []).map((profile) => profile.email.trim().toLowerCase()));
      const usernames = new Set(
        (data ?? [])
          .map((profile) => profile.username?.trim().toLowerCase())
          .filter((username): username is string => Boolean(username)),
      );
      return createTestSetupUsers(rows, { emails, usernames }, (input) => create({ data: input }));
    },
    onError: (error) => toast.error(error instanceof Error ? error.message : "Could not create users."),
  });
  const results = mutation.data ?? [];

  return (
    <div className="mx-auto max-w-6xl space-y-6">
      <PageHeader
        title="Test data setup"
        description="Create users from a pasted CSV list. Existing users are skipped and never changed."
      />
      <section className="space-y-4 rounded-xl border border-border bg-card p-4 sm:p-6">
        <div className="space-y-2">
          <Label htmlFor="test-setup-csv">CSV user list</Label>
          <Textarea
            id="test-setup-csv"
            value={csv}
            onChange={(event) => setCsv(event.target.value)}
            placeholder="name,username,email,role"
            className="min-h-72 font-mono text-sm"
            spellCheck={false}
          />
          <p className="text-sm text-muted-foreground">
            Required columns: name, username, email, role. Roles: Admin, HR, WIFS Manager, ADO, Agent, Employee, Company Manager.
            Each password is the username exactly as pasted.
          </p>
        </div>
        <Button
          type="button"
          onClick={() => mutation.mutate(csv)}
          disabled={!csv.trim()}
          loading={mutation.isPending}
          loadingText="Creating users…"
        >
          Create users
        </Button>
        {mutation.error && (
          <p role="alert" className="text-sm text-destructive">
            {mutation.error instanceof Error ? mutation.error.message : "Could not create users."}
          </p>
        )}
      </section>
      {results.length > 0 && (
        <section className="overflow-x-auto rounded-xl border border-border bg-card" aria-label="User creation results">
          <table className="w-full min-w-[720px] text-sm">
            <thead className="bg-muted text-left text-xs uppercase text-muted-foreground">
              <tr>
                <th className="p-3">Row</th>
                <th className="p-3">Name</th>
                <th className="p-3">Username</th>
                <th className="p-3">Role</th>
                <th className="p-3">Status</th>
                <th className="p-3">Reason</th>
              </tr>
            </thead>
            <tbody className="divide-y divide-border">
              {results.map((result) => (
                <tr key={result.row.line}>
                  <td className="p-3">{result.row.line}</td>
                  <td className="p-3">{result.row.name || "—"}</td>
                  <td className="p-3">{result.row.username || "—"}</td>
                  <td className="p-3">{result.row.role ? ROLE_LABELS[result.row.role] : result.row.roleText || "—"}</td>
                  <td className="p-3">
                    <Badge variant={result.status === "created" ? "default" : result.status === "skipped" ? "secondary" : "destructive"}>
                      {result.status}
                    </Badge>
                  </td>
                  <td className="p-3 text-muted-foreground">{result.reason}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </section>
      )}
    </div>
  );
}
