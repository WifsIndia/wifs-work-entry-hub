import type { Audience } from "@/components/AudienceFields";
import type { AppRole } from "@/lib/auth";

export type AudienceRow = { all_roles: boolean; target_roles: AppRole[]; all_companies: boolean; company_ids: string[] };
export const EVERYONE: Audience = { all_roles: true, roles: [], all_companies: true, company_ids: [] };
export const toAudience = (r: AudienceRow): Audience => ({ all_roles: r.all_roles, roles: r.target_roles, all_companies: r.all_companies, company_ids: r.company_ids });
/** Columns saved for an audience. The single-company column stays in step: set for exactly one company, otherwise empty. */
export const audienceColumns = (a: Audience) => {
  const roles = a.all_roles ? [] : a.roles;
  const companies = a.all_companies ? [] : a.company_ids;
  return { all_roles: a.all_roles, target_roles: roles, all_companies: a.all_companies, company_ids: companies, company_id: companies.length === 1 ? companies[0] ?? null : null };
};
/** Every folder below the given one, at any depth. */
export function descendantFolderIds(folders: { id: string; parent_id: string | null }[], id: string): string[] {
  const out: string[] = [];
  for (let queue = [id]; queue.length; ) {
    const parent = queue.shift()!;
    for (const f of folders) if (f.parent_id === parent && f.id !== id && !out.includes(f.id)) { out.push(f.id); queue.push(f.id); }
  }
  return out;
}
