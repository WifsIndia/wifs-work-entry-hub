import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { AGENT_LEAD_STATUSES, agentLeadInput, filterAgentLeads } from "@/lib/agent-leads";
import { applyCompanyChange, attachedCompanies, categoriesFor, lockedCompanyId, type Catalog } from "@/lib/business";

const id = (n: number) => `00000000-0000-4000-8000-${String(n).padStart(12, "0")}`;
const companies = [{ id: id(1), name: "Care", active: true }, { id: id(2), name: "Star", active: true }, { id: id(3), name: "Old", active: false }];
const catalog: Catalog = {
  categories: [{ id: id(11), code: "H", name: "Health", active: true, sort_order: 1 }, { id: id(12), code: "L", name: "Life", active: true, sort_order: 2 }],
  companies: companies.map((c) => ({ ...c, partner_type: null })),
  offers: [{ company_id: id(1), category_id: id(11) }, { company_id: id(2), category_id: id(12) }],
  products: [], sources: [], lostReasons: [],
};

describe("company field rule for lead and agent lead forms", () => {
  it("shows only attached companies, and all of them to Admin and Super Admin", () => {
    expect(attachedCompanies(companies, { all: false, ids: [id(2)] }).map((c) => c.name)).toEqual(["Star"]);
    expect(attachedCompanies(companies, { all: true, ids: [] }).map((c) => c.name)).toEqual(["Care", "Star"]);
    expect(attachedCompanies(companies, { all: false, ids: [] })).toEqual([]);
  });
  it("preselects and locks only when attached to exactly one company", () => {
    expect(lockedCompanyId(companies, { all: false, ids: [id(2)] })).toBe(id(2));
    expect(lockedCompanyId(companies, { all: false, ids: [id(1), id(2)] })).toBe("");
    expect(lockedCompanyId([companies[0]!], { all: true, ids: [] })).toBe("");
  });
  it("shows only the chosen company's categories and clears what no longer belongs", () => {
    expect(categoriesFor(catalog, id(1)).map((c) => c.name)).toEqual(["Health"]);
    expect(categoriesFor(catalog, "").map((c) => c.name)).toEqual(["Health", "Life"]);
    const form = { category_id: id(11), partner_company_id: id(1), product_id: id(21) };
    expect(applyCompanyChange(catalog, form, id(2))).toEqual({ category_id: "", partner_company_id: id(2), product_id: "" });
    expect(applyCompanyChange(catalog, form, "")).toEqual({ category_id: id(11), partner_company_id: "", product_id: "" });
  });
});

describe("agent leads", () => {
  it("offers exactly the five statuses", () => {
    expect(AGENT_LEAD_STATUSES.map(([, text]) => text)).toEqual(["New", "Contacted", "Interested", "Onboarded", "Not interested"]);
  });
  it("requires name and mobile only", () => {
    expect(agentLeadInput.safeParse({ full_name: "Asha", mobile: "9876543210" }).success).toBe(true);
    expect(agentLeadInput.safeParse({ full_name: "", mobile: "9876543210" }).success).toBe(false);
    expect(agentLeadInput.safeParse({ full_name: "Asha", mobile: " " }).success).toBe(false);
  });
  it("searches by name or mobile together with status and company", () => {
    const rows = [
      { full_name: "Asha Rao", mobile: "98765 43210", status: "new", company_id: id(1) },
      { full_name: "Vikram", mobile: "9000000001", status: "contacted", company_id: id(2) },
    ];
    expect(filterAgentLeads(rows, { q: "asha", status: "", company: "" })).toHaveLength(1);
    expect(filterAgentLeads(rows, { q: "9876543", status: "", company: "" })[0]?.full_name).toBe("Asha Rao");
    expect(filterAgentLeads(rows, { q: "", status: "contacted", company: id(2) })[0]?.full_name).toBe("Vikram");
    expect(filterAgentLeads(rows, { q: "asha", status: "contacted", company: "" })).toEqual([]);
  });
  it("gates rows by the matrix and seeds the default permissions", () => {
    const sql = readFileSync(".lovable/phase7/agent_leads.sql", "utf8");
    for (const action of ["view", "create", "edit", "delete"]) expect(sql).toContain(`has_permission(auth.uid(), 'agent_leads', '${action}')`);
    expect(sql).toContain("created_by = auth.uid() OR public.is_admin(auth.uid())");
    expect(sql).toContain("public.has_role(auth.uid(), 'manager') AND public.can_view_employee(auth.uid(), created_by)");
    expect(sql).toContain("r.base_role IN ('admin', 'ado', 'manager'),\n  r.base_role IN ('admin', 'ado'),\n  r.base_role IN ('admin', 'ado'),\n  r.base_role = 'admin',\n  r.base_role = 'admin'");
  });
});
