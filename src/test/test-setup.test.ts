import { describe, expect, it, vi } from "vitest";
import { createTestSetupUsers, parseTestSetupCsv, parseTestSetupRole } from "@/lib/test-setup";

describe("test data setup", () => {
  it("parses the required columns and preserves the pasted username", () => {
    const rows = parseTestSetupCsv('name,username,email,role\r\n"N, one",Raw@Name,e,Admin\r\n');
    expect(rows).toHaveLength(1);
    expect(rows[0]).toMatchObject({ name: "N, one", username: "Raw@Name", email: "e", role: "admin" });
  });

  it("maps every supported role label", () => {
    expect(["Admin", "HR", "WIFS Manager", "ADO", "Agent", "Employee", "Company Manager"].map(parseTestSetupRole))
      .toEqual(["admin", "hr", "manager", "ado", "agent", "employee", "company_manager"]);
  });

  it("skips existing and repeated accounts without changing them", async () => {
    const create = vi.fn().mockResolvedValue({ id: "new" });
    const rows = parseTestSetupCsv("name,username,email,role\nN,existing,e,Admin\nN2,new-user,e2,HR\nN3,new-user,e3,ADO");
    const results = await createTestSetupUsers(rows, { emails: new Set(["e"]), usernames: new Set(["existing"]) }, create);
    expect(results.map((result) => result.status)).toEqual(["skipped", "created", "skipped"]);
    expect(create).toHaveBeenCalledTimes(1);
    expect(create).toHaveBeenCalledWith({ full_name: "N2", username: "new-user", email: "e2", password: "new-user", role: "hr" });
  });
});
