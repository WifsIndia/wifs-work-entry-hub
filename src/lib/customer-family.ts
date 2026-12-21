import { z } from "zod";
import { GENDERS, dateInput, normalizeMobile, type Customer } from "./business";

export const RELATIONSHIPS = ["Spouse", "Son", "Daughter", "Father", "Mother", "Brother", "Sister", "Other"] as const;
export type FamilyLink = { id: string; customer_id: string; member_id: string; relationship: string };

/** A new family member (name and mobile) or an existing customer to link, never both. */
export const familyMemberInput = z.object({
  customer_id: z.string().uuid(), relationship: z.enum(RELATIONSHIPS),
  member_id: z.string().uuid().optional(),
  full_name: z.string().trim().max(120).default(""), primary_mobile: z.string().trim().max(40).default(""),
  date_of_birth: dateInput.default(""), gender: z.union([z.literal(""), z.enum(GENDERS)]).default(""),
}).superRefine((v, ctx) => {
  if (v.member_id) return;
  if (!v.full_name) ctx.addIssue({ code: "custom", path: ["full_name"], message: "Enter the family member's full name" });
  const digits = normalizeMobile(v.primary_mobile).length;
  if (digits < 6 || digits > 20) ctx.addIssue({ code: "custom", path: ["primary_mobile"], message: "Enter a valid mobile number" });
});

const iso = (y: number, m: number, d: number) => `${y}-${String(m).padStart(2, "0")}-${String(d).padStart(2, "0")}`;
const leap = (y: number) => (y % 4 === 0 && y % 100 !== 0) || y % 400 === 0;
/** The next time a date of birth (or anniversary) comes round, today included. 29 Feb falls on 28 Feb in other years. */
export function nextBirthday(date: string | null, today: string): string | null {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(date ?? "");
  const year = Number(today.slice(0, 4));
  if (!m || !year) return null;
  const month = Number(m[2]); const day = Number(m[3]);
  const on = (y: number) => iso(y, month, month === 2 && day === 29 && !leap(y) ? 28 : day);
  return on(year) >= today ? on(year) : on(year + 1);
}

export type FamilyPerson = { person: Customer; link: FamilyLink | null; relation: string };
/** Everyone sharing the customer's family, each with the link that made them a member and their relationship. */
export function familyOf(customer: Customer, customers: Customer[], links: FamilyLink[]): FamilyPerson[] {
  if (!customer.family_id) return [];
  const name = (id: string) => customers.find((c) => c.id === id)?.full_name ?? "a family member";
  return customers.filter((c) => c.family_id === customer.family_id).map((person) => {
    const link = links.find((l) => l.member_id === person.id) ?? null;
    return { person, link, relation: link ? `${link.relationship} of ${name(link.customer_id)}` : "Main person" };
  }).sort((a, b) => Number(!!a.link) - Number(!!b.link) || a.person.full_name.localeCompare(b.person.full_name));
}
