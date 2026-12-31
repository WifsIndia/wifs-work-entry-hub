import { describe, expect, it } from "vitest";
import { readFileSync } from "node:fs";

const migration = readFileSync(".lovable/phase12/reporting_reason_optional.sql", "utf8");
const dialog = readFileSync("src/components/EmployeeEditDialog.tsx", "utf8");

describe("reporting change reason is optional", () => {
  it("drops the database requirement for a reporting change reason", () => {
    expect(migration).not.toContain("REPORTING_REASON_REQUIRED");
    expect(migration).toContain("ALTER TABLE public.reporting_history ALTER COLUMN reason DROP NOT NULL");
  });

  it("keeps every other reporting rule in place", () => {
    for (const rule of [
      "REPORTING_CHANGE_NOT_ALLOWED",
      "REPORTING_SELF_NOT_ALLOWED",
      "INVALID_REPORTING_MANAGER",
      "REPORTING_CYCLE",
      "REPORTING_ROLE_CHANGE_CONFLICT",
      "SUPER_ADMIN_PROTECTED",
      "ONLY_SUPER_ADMIN",
    ]) expect(migration).toContain(rule);
  });

  it("still stores a reason when one is given", () => {
    expect(migration).toContain("_why text := nullif(btrim(coalesce(_reason, '')), '')");
    expect(migration).toContain("INSERT INTO public.reporting_history(employee_id, manager_id, is_primary, start_date, created_by, reason)");
  });

  it("does not block saving the edit user form without a reason", () => {
    expect(dialog).not.toContain("reportingChanged && !reportingReason.trim()");
    expect(dialog).not.toContain("Enter a reason for changing reporting managers.");
    expect(dialog).toContain('<Field label="Reason for reporting change (optional)">');
  });
});
