import type { AppRole } from "@/lib/auth";
import { roleRank } from "@/lib/user-order";

/** Read-only view of the reporting structure. Primary manager = profiles.manager_id; additional = employee_managers. */
export type OrgPerson = {
  id: string; full_name: string; email: string; employee_code: string | null; designation: string | null;
  status: "active" | "inactive"; manager_id: string | null; role: AppRole;
};
export type OrgLink = { employee_id: string; manager_id: string };

export type OrgNode = {
  person: OrgPerson;
  /** Primary manager, only when that person is in the loaded list. Never inferred. */
  primaryManagerId: string | null;
  /** A primary manager is recorded but that user is not available (for example, deleted). */
  primaryManagerUnavailable: boolean;
  /** Stored links form a loop; this person is shown at the top level so the tree stays finite. */
  inLoop: boolean;
  additionalManagerIds: string[];
  /** People whose primary manager is this person. Each person appears under exactly one parent. */
  reportIds: string[];
  /** People who report here as an additional manager; shown as references, never as tree nodes. */
  additionalReportIds: string[];
};

export type OrgTree = { nodes: Map<string, OrgNode>; rootIds: string[] };

export function buildOrgTree(people: OrgPerson[], links: OrgLink[]): OrgTree {
  const nodes = new Map<string, OrgNode>();
  for (const person of people) {
    const hasPrimary = !!person.manager_id && person.manager_id !== person.id;
    nodes.set(person.id, {
      person, primaryManagerId: null, primaryManagerUnavailable: false, inLoop: false,
      additionalManagerIds: [], reportIds: [], additionalReportIds: [],
    });
    const node = nodes.get(person.id);
    if (node && hasPrimary) node.primaryManagerId = person.manager_id;
  }
  for (const node of nodes.values()) {
    if (!node.primaryManagerId) continue;
    const manager = nodes.get(node.primaryManagerId);
    if (manager) manager.reportIds.push(node.person.id);
    else { node.primaryManagerId = null; node.primaryManagerUnavailable = true; }
  }
  for (const link of links) {
    const node = nodes.get(link.employee_id);
    const manager = nodes.get(link.manager_id);
    if (!node || !manager || link.employee_id === link.manager_id) continue;
    if (link.manager_id === node.person.manager_id || node.additionalManagerIds.includes(link.manager_id)) continue;
    node.additionalManagerIds.push(link.manager_id);
    manager.additionalReportIds.push(link.employee_id);
  }

  const order = (ids: string[]) => ids.sort((a, b) => {
    const x = nodes.get(a)?.person, y = nodes.get(b)?.person;
    if (!x || !y) return 0;
    return roleRank(x.role) - roleRank(y.role)
      || x.full_name.localeCompare(y.full_name, undefined, { sensitivity: "base" }) || x.id.localeCompare(y.id);
  });

  const rootIds = [...nodes.values()].filter((node) => !node.primaryManagerId).map((node) => node.person.id);
  const reached = new Set<string>();
  const walk = (start: string) => {
    const stack = [start];
    while (stack.length) {
      const id = stack.pop();
      if (!id || reached.has(id)) continue;
      reached.add(id);
      stack.push(...(nodes.get(id)?.reportIds ?? []));
    }
  };
  rootIds.forEach(walk);
  // Anyone not reachable from a top-level person sits in a loop: detach one member so it can be displayed.
  for (const id of order([...nodes.keys()])) {
    if (reached.has(id)) continue;
    const node = nodes.get(id);
    if (!node) continue;
    const parent = node.primaryManagerId ? nodes.get(node.primaryManagerId) : undefined;
    if (parent) parent.reportIds = parent.reportIds.filter((reportId) => reportId !== id);
    node.inLoop = true;
    rootIds.push(id);
    walk(id);
  }

  for (const node of nodes.values()) {
    order(node.reportIds); order(node.additionalReportIds); order(node.additionalManagerIds);
  }
  return { nodes, rootIds: order(rootIds) };
}

/** Chain of primary managers above a person, nearest first. */
export function ancestorIds(tree: OrgTree, id: string): string[] {
  const chain: string[] = [];
  const seen = new Set([id]);
  let current = tree.nodes.get(id);
  while (current && !current.inLoop && current.primaryManagerId && !seen.has(current.primaryManagerId)) {
    chain.push(current.primaryManagerId);
    seen.add(current.primaryManagerId);
    current = tree.nodes.get(current.primaryManagerId);
  }
  return chain;
}

export type OrgFilters = { search: string; role: string; managerId: string };

export function hasActiveFilters(filters: OrgFilters): boolean {
  return !!(filters.search.trim() || filters.role || filters.managerId);
}

/** People matching every active filter, or null when no filter is set. A manager filter matches primary and additional reports. */
export function matchingIds(tree: OrgTree, filters: OrgFilters): Set<string> | null {
  if (!hasActiveFilters(filters)) return null;
  const needle = filters.search.trim().toLowerCase();
  const matches = new Set<string>();
  for (const node of tree.nodes.values()) {
    if (needle && !node.person.full_name.toLowerCase().includes(needle)) continue;
    if (filters.role && node.person.role !== filters.role) continue;
    if (filters.managerId && node.person.manager_id !== filters.managerId && !node.additionalManagerIds.includes(filters.managerId)) continue;
    matches.add(node.person.id);
  }
  return matches;
}

/** Matches plus the managers above them, so each result is shown in its place in the hierarchy. */
export function visibleIds(tree: OrgTree, matches: Set<string>): Set<string> {
  const visible = new Set(matches);
  for (const id of matches) for (const ancestor of ancestorIds(tree, id)) visible.add(ancestor);
  return visible;
}
