import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { customerInput, type Customer } from "@/lib/business";
import { RELATIONSHIPS, familyMemberInput, familyOf, nextBirthday } from "@/lib/customer-family";
import { MODULE_GROUPS } from "@/components/settings/Policies";

const sql = readFileSync(".lovable/phase8/customer_family_documents.sql", "utf8");
const id = (n: number) => `00000000-0000-4000-8000-${String(n).padStart(12, "0")}`;
const person = (n: number, name: string, family: string | null, dob: string | null = null) =>
  ({ id: id(n), full_name: name, family_id: family, date_of_birth: dob }) as Customer;

describe("customer family", () => {
  it("offers the eight relationships", () => {
    expect([...RELATIONSHIPS]).toEqual(["Spouse", "Son", "Daughter", "Father", "Mother", "Brother", "Sister", "Other"]);
  });
  it("gives the next birthday from today onwards", () => {
    expect(nextBirthday("1990-12-25", "2026-12-21")).toBe("2026-12-25");
    expect(nextBirthday("1990-12-21", "2026-12-21")).toBe("2026-12-21");
    expect(nextBirthday("1990-03-05", "2026-12-21")).toBe("2027-03-05");
    expect(nextBirthday("1992-02-29", "2026-12-21")).toBe("2027-02-28");
    expect(nextBirthday("1992-02-29", "2027-12-21")).toBe("2028-02-29");
    expect(nextBirthday(null, "2026-12-21")).toBeNull();
  });
  it("lists everyone with the same family, with the relationship to the main person", () => {
    const customers = [person(1, "Ravi", "f1"), person(2, "Meena", "f1"), person(3, "Arun", "f1"), person(4, "Stranger", "f2"), person(5, "Alone", null)];
    const links = [{ id: id(10), customer_id: id(1), member_id: id(2), relationship: "Spouse" }, { id: id(11), customer_id: id(1), member_id: id(3), relationship: "Son" }];
    const fromMain = familyOf(customers[0]!, customers, links);
    expect(fromMain.map((f) => [f.person.full_name, f.relation])).toEqual([["Ravi", "Main person"], ["Arun", "Son of Ravi"], ["Meena", "Spouse of Ravi"]]);
    // The same family shows on a member's page.
    expect(familyOf(customers[1]!, customers, links).map((f) => f.person.full_name)).toEqual(["Ravi", "Arun", "Meena"]);
    expect(familyOf(customers[4]!, customers, links)).toEqual([]);
  });
  it("needs a name and mobile for a new member, or an existing customer to link", () => {
    const base = { customer_id: id(1), relationship: "Spouse" };
    expect(familyMemberInput.safeParse({ ...base, full_name: "Meena", primary_mobile: "9876543210" }).success).toBe(true);
    expect(familyMemberInput.safeParse({ ...base, full_name: "", primary_mobile: "9876543210" }).success).toBe(false);
    expect(familyMemberInput.safeParse({ ...base, member_id: id(2) }).success).toBe(true);
    expect(familyMemberInput.safeParse({ ...base, relationship: "Cousin", member_id: id(2) }).success).toBe(false);
  });
  it("keeps personal details optional on the customer form", () => {
    expect(customerInput.safeParse({ full_name: "Ravi", primary_mobile: "9876543210" }).success).toBe(true);
    expect(customerInput.safeParse({ full_name: "Ravi", primary_mobile: "9876543210", personal: { date_of_birth: "1990-02-30" } }).success).toBe(false);
  });
  it("is a matrix module under Business with the agreed defaults", () => {
    const business = MODULE_GROUPS.find((g) => g.title === "Business")!;
    expect(business.modules.find((m) => m.key === "customer_family")?.label).toBe("Customer Family & Personal Details");
    expect(business.modules.find((m) => m.key === "leads")?.label).toBe("Customer Leads");
    // HR view only; Admin and Super Admin delete; Company Manager gets no row at all.
    expect(sql).toContain("r.base_role <> 'hr'");
    expect(sql).toContain("r.base_role IN ('super_admin', 'admin'),");
    expect(sql).toContain("WHERE r.is_system AND r.base_role IN ('super_admin', 'admin', 'hr', 'manager', 'ado', 'agent', 'employee')");
  });
  it("checks family links through the matrix and the customer's own visibility", () => {
    for (const action of ["view", "create", "edit", "delete"]) expect(sql).toContain(`'customer_family', '${action}')`);
    expect(sql.match(/can_access_customer\(\(select auth\.uid\(\)\), customer_id, 'view'\)/g)).toHaveLength(5);
  });
});
