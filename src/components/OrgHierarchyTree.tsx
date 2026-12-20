import { useEffect, useMemo, useState } from "react";
import { ChevronDown, ChevronRight, CornerDownRight, RotateCcw } from "lucide-react";
import type { AppRole } from "@/lib/auth";
import { ROLE_LABELS } from "@/lib/employment";
import { ROLE_ORDER } from "@/lib/user-order";
import {
  ancestorIds, buildOrgTree, hasActiveFilters, matchingIds, visibleIds,
  type OrgFilters, type OrgLink, type OrgNode, type OrgPerson, type OrgTree,
} from "@/lib/org-hierarchy";
import { cn } from "@/lib/utils";
import { Empty, StatusPill } from "@/components/AppShell";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { SearchSelect } from "@/components/ui/search-select";
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from "@/components/ui/dialog";

const NO_FILTERS: OrgFilters = { search: "", role: "", managerId: "" };

function nameOf(tree: OrgTree, id: string | null): string {
  const person = id ? tree.nodes.get(id)?.person : undefined;
  return person ? person.full_name || person.email : "User not available";
}

function roleOf(tree: OrgTree, id: string): string {
  const role: AppRole | undefined = tree.nodes.get(id)?.person.role;
  return role ? ROLE_LABELS[role] : "Role unavailable";
}

/** Everyone down to the second level is open at first; deeper branches open on demand. */
function initialExpanded(tree: OrgTree): Set<string> {
  const open = new Set(tree.rootIds);
  for (const id of tree.rootIds) for (const reportId of tree.nodes.get(id)?.reportIds ?? []) open.add(reportId);
  return open;
}

export function OrgHierarchyTree({ people, links }: { people: OrgPerson[]; links: OrgLink[] }) {
  const tree = useMemo(() => buildOrgTree(people, links), [people, links]);
  const [filters, setFilters] = useState<OrgFilters>(NO_FILTERS);
  const [expanded, setExpanded] = useState<Set<string>>(() => initialExpanded(tree));
  const [detailId, setDetailId] = useState<string | null>(null);
  const [locatedId, setLocatedId] = useState<string | null>(null);

  const filtering = hasActiveFilters(filters);
  const matches = useMemo(() => matchingIds(tree, filters), [tree, filters]);
  const visible = useMemo(() => (matches ? visibleIds(tree, matches) : null), [tree, matches]);

  const managerOptions = useMemo(() => [...tree.nodes.values()]
    .filter((node) => node.reportIds.length + node.additionalReportIds.length > 0)
    .sort((a, b) => a.person.full_name.localeCompare(b.person.full_name, undefined, { sensitivity: "base" }))
    .map((node) => ({ value: node.person.id, label: node.person.full_name || node.person.email, hint: ROLE_LABELS[node.person.role] })), [tree]);

  useEffect(() => {
    if (!locatedId) return;
    document.getElementById(`org-node-${locatedId}`)?.scrollIntoView({ block: "center", behavior: "smooth" });
  }, [locatedId, expanded, filtering]);

  const toggle = (id: string) => setExpanded((current) => {
    const next = new Set(current);
    if (next.has(id)) next.delete(id); else next.add(id);
    return next;
  });

  /** Shows a person in their place in the full tree: clears filters and opens every manager above them. */
  const locate = (id: string) => {
    setFilters(NO_FILTERS);
    setExpanded((current) => new Set([...current, ...ancestorIds(tree, id)]));
    setLocatedId(id);
    setDetailId(null);
  };

  const withReports = [...tree.nodes.values()].filter((node) => node.reportIds.length + node.additionalReportIds.length > 0).map((node) => node.person.id);
  const shownRoots = visible ? tree.rootIds.filter((id) => visible.has(id)) : tree.rootIds;

  return (
    <section className="space-y-4" aria-label="Organizational Hierarchy">
      <div className="grid gap-2 sm:grid-cols-2 lg:grid-cols-[minmax(0,1fr)_13rem_15rem_auto]">
        <Input aria-label="Search by employee name" placeholder="Search by employee name" value={filters.search} onChange={(event) => setFilters({ ...filters, search: event.target.value })} />
        <SearchSelect
          aria-label="Filter by role" noneLabel="All roles" value={filters.role}
          onChange={(role) => setFilters({ ...filters, role })}
          options={ROLE_ORDER.map((role) => ({ value: role, label: ROLE_LABELS[role] }))}
        />
        <SearchSelect
          aria-label="Filter by reporting manager" noneLabel="All reporting managers" value={filters.managerId}
          onChange={(managerId) => setFilters({ ...filters, managerId })} options={managerOptions}
        />
        <Button variant="outline" onClick={() => { setFilters(NO_FILTERS); setLocatedId(null); }} disabled={!filtering}><RotateCcw /> Reset filters</Button>
      </div>

      <div className="flex flex-wrap items-center justify-between gap-x-6 gap-y-2 text-xs text-muted-foreground">
        <div className="flex flex-wrap items-center gap-x-5 gap-y-1">
          <span className="inline-flex items-center gap-2"><span className="inline-block h-0 w-6 border-t-2 border-primary" aria-hidden="true" /> Primary reporting manager</span>
          <span className="inline-flex items-center gap-2"><span className="inline-block h-0 w-6 border-t-2 border-dashed border-muted-foreground" aria-hidden="true" /> Additional reporting manager</span>
          <span aria-live="polite">{matches ? `${matches.size} of ${tree.nodes.size} users match` : `${tree.nodes.size} users`}</span>
        </div>
        {!filtering && (
          <div className="flex flex-wrap gap-2">
            <Button size="sm" variant="outline" onClick={() => setExpanded(new Set(withReports))}>Expand all</Button>
            <Button size="sm" variant="outline" onClick={() => setExpanded(new Set())}>Collapse all</Button>
          </div>
        )}
      </div>

      {shownRoots.length === 0 ? <Empty>{filtering ? "No users match these filters." : "No users to show."}</Empty> : (
        <div className="overflow-x-auto rounded-lg border border-border bg-card p-3">
          <ul role="tree" aria-label="Reporting structure" className="min-w-[36rem] space-y-1">
            {shownRoots.map((id) => (
              <Branch key={id} id={id} level={1} tree={tree} expanded={expanded} visible={visible} matches={matches}
                locatedId={locatedId} onToggle={toggle} onOpen={setDetailId} onLocate={locate} />
            ))}
          </ul>
        </div>
      )}

      {detailId && tree.nodes.get(detailId) && (
        <DetailDialog node={tree.nodes.get(detailId) as OrgNode} tree={tree} onClose={() => setDetailId(null)} onLocate={locate} onOpen={setDetailId} />
      )}
    </section>
  );
}

type BranchProps = {
  id: string; level: number; tree: OrgTree; expanded: Set<string>; visible: Set<string> | null; matches: Set<string> | null;
  locatedId: string | null; onToggle: (id: string) => void; onOpen: (id: string) => void; onLocate: (id: string) => void;
};

function Branch({ id, level, tree, expanded, visible, matches, locatedId, onToggle, onOpen, onLocate }: BranchProps) {
  const node = tree.nodes.get(id);
  if (!node) return null;
  const { person } = node;
  // While filtering, only branches that lead to a match are shown, already opened.
  const reports = visible ? node.reportIds.filter((reportId) => visible.has(reportId)) : node.reportIds;
  const additional = visible ? [] : node.additionalReportIds;
  const expandable = reports.length + additional.length > 0;
  const open = visible ? reports.length > 0 : expanded.has(id);
  const isMatch = !!matches?.has(id);
  const label = person.full_name || person.email;

  return (
    <li role="treeitem" aria-level={level} aria-expanded={expandable ? open : undefined} aria-label={`${label}, ${ROLE_LABELS[person.role]}`}>
      <div
        id={`org-node-${id}`}
        className={cn(
          "flex min-w-0 items-start gap-2 rounded-md border border-transparent px-2 py-1.5",
          isMatch && "border-primary/40 bg-accent/20",
          locatedId === id && "border-primary bg-accent/40",
          matches && !isMatch && "opacity-70",
        )}
      >
        {expandable && !visible ? (
          <Button variant="ghost" size="icon" className="size-7 shrink-0" onClick={() => onToggle(id)} aria-label={`${open ? "Collapse" : "Expand"} ${label}`}>
            {open ? <ChevronDown /> : <ChevronRight />}
          </Button>
        ) : <span className="size-7 shrink-0" aria-hidden="true" />}
        <div className="min-w-0 flex-1">
          <div className="flex min-w-0 flex-wrap items-center gap-x-2 gap-y-1">
            <button type="button" onClick={() => onOpen(id)} className="min-w-0 truncate text-left text-sm font-semibold hover:underline focus-visible:underline focus-visible:outline-hidden">
              {label}
            </button>
            <span className="inline-flex rounded-sm bg-secondary px-2 py-0.5 text-xs text-secondary-foreground">{ROLE_LABELS[person.role]}</span>
            {person.employee_code && <span className="text-xs text-muted-foreground">ID {person.employee_code}</span>}
            {person.status === "inactive" && <StatusPill status="INACTIVE" />}
            {(node.reportIds.length > 0 || node.additionalReportIds.length > 0) && (
              <span className="text-xs text-muted-foreground">
                {node.reportIds.length} direct {node.reportIds.length === 1 ? "report" : "reports"}
                {node.additionalReportIds.length > 0 && ` · ${node.additionalReportIds.length} additional`}
              </span>
            )}
          </div>
          <div className="mt-0.5 flex min-w-0 flex-wrap items-center gap-x-2 gap-y-1 text-xs text-muted-foreground">
            {node.primaryManagerId
              ? <span>Primary manager: <span className="font-medium text-foreground">{nameOf(tree, node.primaryManagerId)}</span></span>
              : <span>{node.primaryManagerUnavailable ? "Primary manager not available" : "No reporting manager"}</span>}
            {node.inLoop && <span className="text-destructive">Reporting loop in saved data</span>}
            {node.additionalManagerIds.map((managerId) => (
              <button key={managerId} type="button" onClick={() => onLocate(managerId)} title="Show this manager in the hierarchy"
                className="inline-flex max-w-full items-center gap-1 rounded-full border border-dashed border-muted-foreground/60 px-2 py-0.5 hover:bg-muted">
                <span className="truncate">Also reports to {nameOf(tree, managerId)}</span>
              </button>
            ))}
          </div>
        </div>
      </div>
      {open && expandable && (
        <ul role="group" className="ml-5 space-y-1 border-l-2 border-primary/60 pl-3 pt-1">
          {reports.map((reportId) => (
            <Branch key={reportId} id={reportId} level={level + 1} tree={tree} expanded={expanded} visible={visible} matches={matches}
              locatedId={locatedId} onToggle={onToggle} onOpen={onOpen} onLocate={onLocate} />
          ))}
          {additional.length > 0 && (
            <li role="none" className="-ml-3.5 border-l-2 border-dashed border-muted-foreground/60 pl-3">
              <p className="px-2 pt-1 text-xs font-medium uppercase tracking-wide text-muted-foreground">Additional reports</p>
              <ul className="space-y-0.5 pb-1">
                {additional.map((reportId) => (
                  <li key={reportId}>
                    <button type="button" onClick={() => onLocate(reportId)} title="Show this person under their primary manager"
                      className="flex w-full min-w-0 flex-wrap items-center gap-x-2 gap-y-0.5 rounded-md px-2 py-1 text-left text-xs text-muted-foreground hover:bg-muted">
                      <CornerDownRight className="size-3.5 shrink-0" aria-hidden="true" />
                      <span className="font-medium text-foreground">{nameOf(tree, reportId)}</span>
                      <span>{roleOf(tree, reportId)}</span>
                      <span>· primary manager: {tree.nodes.get(reportId)?.primaryManagerId ? nameOf(tree, tree.nodes.get(reportId)?.primaryManagerId ?? null) : "none"}</span>
                    </button>
                  </li>
                ))}
              </ul>
            </li>
          )}
        </ul>
      )}
    </li>
  );
}

function DetailDialog({ node, tree, onClose, onLocate, onOpen }: { node: OrgNode; tree: OrgTree; onClose: () => void; onLocate: (id: string) => void; onOpen: (id: string) => void }) {
  const { person } = node;
  const personLink = (id: string) => (
    <button type="button" onClick={() => onOpen(id)} className="font-medium text-primary hover:underline">{nameOf(tree, id)}</button>
  );
  return (
    <Dialog open onOpenChange={(open) => !open && onClose()}>
      <DialogContent className="max-h-[85vh] overflow-y-auto">
        <DialogHeader>
          <DialogTitle>{person.full_name || person.email}</DialogTitle>
          <DialogDescription>{ROLE_LABELS[person.role]}{person.designation ? ` · ${person.designation}` : ""}</DialogDescription>
        </DialogHeader>
        <dl className="grid grid-cols-[auto_minmax(0,1fr)] gap-x-4 gap-y-2 text-sm">
          <dt className="text-muted-foreground">Employee ID</dt><dd>{person.employee_code || "—"}</dd>
          <dt className="text-muted-foreground">Email</dt><dd className="break-words">{person.email}</dd>
          <dt className="text-muted-foreground">Status</dt><dd><StatusPill status={person.status} /></dd>
          <dt className="text-muted-foreground">Primary manager</dt>
          <dd>
            {node.primaryManagerId
              ? <>{personLink(node.primaryManagerId)} <span className="text-xs text-muted-foreground">· {roleOf(tree, node.primaryManagerId)}</span></>
              : node.primaryManagerUnavailable ? "Not available" : "None"}
          </dd>
          <dt className="text-muted-foreground">Additional managers</dt>
          <dd>
            {node.additionalManagerIds.length === 0 ? "None" : (
              <ul className="space-y-1">
                {node.additionalManagerIds.map((id) => (
                  <li key={id}>{personLink(id)} <span className="text-xs text-muted-foreground">· {roleOf(tree, id)}</span></li>
                ))}
              </ul>
            )}
          </dd>
          <dt className="text-muted-foreground">Direct reports</dt>
          <dd>
            {node.reportIds.length === 0 ? "None" : (
              <ul className="space-y-1">
                {node.reportIds.map((id) => (
                  <li key={id}>{personLink(id)} <span className="text-xs text-muted-foreground">· {roleOf(tree, id)}</span></li>
                ))}
              </ul>
            )}
          </dd>
          {node.additionalReportIds.length > 0 && (
            <>
              <dt className="text-muted-foreground">Additional reports</dt>
              <dd>
                <ul className="space-y-1">
                  {node.additionalReportIds.map((id) => (
                    <li key={id}>{personLink(id)} <span className="text-xs text-muted-foreground">· {roleOf(tree, id)}</span></li>
                  ))}
                </ul>
              </dd>
            </>
          )}
        </dl>
        <DialogFooter>
          <Button variant="outline" onClick={() => onLocate(person.id)}>Show in hierarchy</Button>
          <Button onClick={onClose}>Close</Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}
