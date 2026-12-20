import type { AppRole } from "@/lib/auth";
import { isSupportSubjectRole } from "@/lib/support-assignment-plan";

/** Read-only view of active support assignments. Kept apart from reporting: nothing here reads manager links. */
export type SupportPerson = { id: string; full_name: string; email: string; role: AppRole };
export type SupportRow = { id: string; subject_id: string; helper_id: string; is_primary: boolean; start_date: string };
export type SupportEdge = { id: string; subjectId: string; helperId: string; isPrimary: boolean; startDate: string };

export type SupportMap = {
  people: Map<string, SupportPerson>;
  bySubject: Map<string, SupportEdge[]>;
  byHelper: Map<string, SupportEdge[]>;
  total: number;
};

const byName = (people: Map<string, SupportPerson>) => (a: string, b: string) =>
  (people.get(a)?.full_name ?? "").localeCompare(people.get(b)?.full_name ?? "", undefined, { sensitivity: "base" }) || a.localeCompare(b);

/** Each active subject–helper pair appears once, even if the same row is delivered twice. */
export function buildSupportMap(people: SupportPerson[], rows: SupportRow[]): SupportMap {
  const directory = new Map(people.map((person) => [person.id, person]));
  const bySubject = new Map<string, SupportEdge[]>();
  const byHelper = new Map<string, SupportEdge[]>();
  const seen = new Set<string>();
  let total = 0;
  for (const row of rows) {
    const pair = `${row.subject_id}|${row.helper_id}`;
    if (seen.has(row.id) || seen.has(pair)) continue;
    seen.add(row.id); seen.add(pair);
    const edge: SupportEdge = { id: row.id, subjectId: row.subject_id, helperId: row.helper_id, isPrimary: row.is_primary, startDate: row.start_date };
    bySubject.set(edge.subjectId, [...(bySubject.get(edge.subjectId) ?? []), edge]);
    byHelper.set(edge.helperId, [...(byHelper.get(edge.helperId) ?? []), edge]);
    total += 1;
  }
  const name = byName(directory);
  for (const edges of bySubject.values()) edges.sort((a, b) => Number(b.isPrimary) - Number(a.isPrimary) || name(a.helperId, b.helperId));
  for (const edges of byHelper.values()) edges.sort((a, b) => name(a.subjectId, b.subjectId));
  return { people: directory, bySubject, byHelper, total };
}

export type SupportFilters = { search: string; subjectRole: string; helperRole: string; onlyWithHelpers: boolean };
export const NO_SUPPORT_FILTERS: SupportFilters = { search: "", subjectRole: "", helperRole: "", onlyWithHelpers: false };

export function hasSupportFilters(filters: SupportFilters): boolean {
  return !!(filters.search.trim() || filters.subjectRole || filters.helperRole || filters.onlyWithHelpers);
}

export type SupportCard = { person: SupportPerson; edges: SupportEdge[] };

const includesName = (map: SupportMap, id: string, needle: string) => (map.people.get(id)?.full_name ?? "").toLowerCase().includes(needle);

/** Everyone who can receive support (ADO, Agent, Company Manager), including those with no helper yet. */
export function subjectCards(map: SupportMap, filters: SupportFilters): SupportCard[] {
  const needle = filters.search.trim().toLowerCase();
  const name = byName(map.people);
  return [...map.people.values()]
    .filter((person) => isSupportSubjectRole(person.role) || map.bySubject.has(person.id))
    .map((person) => ({ person, edges: map.bySubject.get(person.id) ?? [] }))
    .filter(({ person, edges }) => {
      if (filters.subjectRole && person.role !== filters.subjectRole) return false;
      if (filters.onlyWithHelpers && edges.length === 0) return false;
      if (filters.helperRole && !edges.some((edge) => map.people.get(edge.helperId)?.role === filters.helperRole)) return false;
      return !needle || includesName(map, person.id, needle) || edges.some((edge) => includesName(map, edge.helperId, needle));
    })
    .sort((a, b) => name(a.person.id, b.person.id));
}

/** Everyone who currently supports at least one subject. */
export function helperCards(map: SupportMap, filters: SupportFilters): SupportCard[] {
  const needle = filters.search.trim().toLowerCase();
  const name = byName(map.people);
  return [...map.people.values()]
    .filter((person) => map.byHelper.has(person.id))
    .map((person) => ({ person, edges: map.byHelper.get(person.id) ?? [] }))
    .filter(({ person, edges }) => {
      if (filters.helperRole && person.role !== filters.helperRole) return false;
      if (filters.subjectRole && !edges.some((edge) => map.people.get(edge.subjectId)?.role === filters.subjectRole)) return false;
      return !needle || includesName(map, person.id, needle) || edges.some((edge) => includesName(map, edge.subjectId, needle));
    })
    .sort((a, b) => name(a.person.id, b.person.id));
}
