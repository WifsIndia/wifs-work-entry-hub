import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { audienceColumns, descendantFolderIds, toAudience } from "@/lib/documents";

const sql = readFileSync(".lovable/phase8/customer_family_documents.sql", "utf8");

describe("document visibility", () => {
  it("sets the single company only when exactly one company is chosen", () => {
    expect(audienceColumns({ all_roles: true, roles: [], all_companies: false, company_ids: ["c1"] }).company_id).toBe("c1");
    expect(audienceColumns({ all_roles: true, roles: [], all_companies: false, company_ids: ["c1", "c2"] }).company_id).toBeNull();
    expect(audienceColumns({ all_roles: true, roles: [], all_companies: true, company_ids: ["c1"] })).toMatchObject({ company_id: null, company_ids: [] });
  });
  it("copies a folder's four fields to what is saved inside it", () => {
    const folder = { all_roles: false, target_roles: ["ado" as const, "agent" as const], all_companies: false, company_ids: ["c1", "c2"] };
    expect(audienceColumns(toAudience(folder))).toEqual({ ...folder, company_id: null });
  });
  it("finds every subfolder at any depth", () => {
    const folders = [{ id: "a", parent_id: null }, { id: "b", parent_id: "a" }, { id: "c", parent_id: "b" }, { id: "d", parent_id: null }, { id: "e", parent_id: "d" }];
    expect(descendantFolderIds(folders, "a")).toEqual(["b", "c"]);
    expect(descendantFolderIds(folders, "c")).toEqual([]);
  });
  it("lets editors see everything and others only what matches their roles and companies", () => {
    expect(sql.match(/has_permission\(auth\.uid\(\), 'documents', 'edit'\)\s+OR \(public\.has_permission\(auth\.uid\(\), 'documents', 'view'\) AND public\.can_access_company\(auth\.uid\(\), company_id\)\s+AND public\.wifs_audience_ok\(all_roles, target_roles, all_companies, company_ids\)\)/g)).toHaveLength(2);
    // Personal employee documents keep their existing rule.
    expect(sql).toContain("ELSE (employee_id = auth.uid() OR (public.has_permission(auth.uid(), 'documents', 'view')");
  });
});
