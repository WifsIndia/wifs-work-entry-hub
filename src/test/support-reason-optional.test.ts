import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const migration = readFileSync(".lovable/phase11/support_reason_optional.sql", "utf8");
const dialog = readFileSync("src/components/EmployeeEditDialog.tsx", "utf8");
const page = readFileSync("src/components/SupportAssignmentsManagement.tsx", "utf8");

function functionSql(name: string) {
  const start = migration.indexOf(`CREATE OR REPLACE FUNCTION public.${name}(`);
  if (start < 0) return "";
  const end = migration.indexOf("\n$function$;", start);
  return end < 0 ? "" : migration.slice(start, end);
}

describe("support assignment reason is optional", () => {
  it("drops the not-null rule on the stored reason", () => {
    expect(migration).toContain("ALTER TABLE public.support_assignments ALTER COLUMN reason DROP NOT NULL");
  });

  it("lets every write function save with an empty reason", () => {
    for (const name of [
      "wifs_support_add_helper",
      "wifs_support_remove_helper",
      "wifs_support_transfer_helper",
      "wifs_support_change_primary",
    ]) {
      const body = functionSql(name);
      expect(body).not.toContain("SUPPORT_ASSIGNMENT_REASON_REQUIRED");
      expect(body).toContain("IF _actor IS NULL OR NOT public.is_admin(_actor)");
      expect(body).toContain("pg_advisory_xact_lock(hashtextextended('support_assignments:' || _subject::text, 0))");
    }
  });

  it("still requires the actor to close an assignment, without demanding a reason", () => {
    const guard = functionSql("wifs_guard_support_assignment");
    expect(guard).not.toContain("SUPPORT_ASSIGNMENT_CLOSE_REASON_REQUIRED");
    expect(guard).toContain("IF NEW.ended_by IS DISTINCT FROM _actor THEN");
  });

  it("lets an assignment close without a reason", () => {
    expect(migration).toContain("DROP CONSTRAINT IF EXISTS support_assignments_close_metadata");
    const close = migration.slice(migration.indexOf("ADD CONSTRAINT support_assignments_close_metadata"));
    expect(close).toContain("end_date IS NOT NULL AND ended_by IS NOT NULL");
    expect(close).not.toContain("end_reason IS NOT NULL");
  });

  it("keeps the reason box out of the save buttons", () => {
    expect(dialog).not.toContain("supportChanged && !supportReason.trim()");
    expect(dialog).toContain('label="Reason for support helper change (optional)"');
    expect(page).not.toContain("!reason.trim()");
    expect(page).toContain("<Label>Reason (optional)</Label>");
  });
});
