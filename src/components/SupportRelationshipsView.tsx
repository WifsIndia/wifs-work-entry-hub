import { useMemo, useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { History, RotateCcw, Star } from "lucide-react";
import { supabase } from "@/integrations/supabase/client";
import { ROLE_LABELS } from "@/lib/employment";
import { SUPPORT_HELPER_ROLES, SUPPORT_SUBJECT_ROLES } from "@/lib/support-assignment-plan";
import {
  buildSupportMap, helperCards, hasSupportFilters, NO_SUPPORT_FILTERS, subjectCards,
  type SupportCard, type SupportFilters, type SupportMap, type SupportPerson, type SupportRow,
} from "@/lib/support-relationships";
import { Empty, Loading, StatusPill } from "@/components/AppShell";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Switch } from "@/components/ui/switch";
import { SearchSelect } from "@/components/ui/search-select";
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from "@/components/ui/dialog";

type Mode = "subject" | "helper";
type Selection = { by: Mode; person: SupportPerson };
const PAGE = 60;

function nameOf(map: SupportMap, id: string | null): string {
  const person = id ? map.people.get(id) : undefined;
  return person ? person.full_name || person.email : "User not available";
}
function roleOf(map: SupportMap, id: string): string {
  const person = map.people.get(id);
  return person ? ROLE_LABELS[person.role] : "Role unavailable";
}

/** Read-only picture of who supports whom. Changes are made on the Support Assignments page. */
export function SupportRelationshipsView({ people }: { people: SupportPerson[] }) {
  const [mode, setMode] = useState<Mode>("subject");
  const [filters, setFilters] = useState<SupportFilters>(NO_SUPPORT_FILTERS);
  const [shown, setShown] = useState(PAGE);
  const [selection, setSelection] = useState<Selection | null>(null);

  // One cached read of every active assignment; search, filters and both modes work from it.
  const active = useQuery({
    queryKey: ["support-relationships-active"],
    staleTime: 60_000,
    refetchOnMount: "always",
    refetchOnWindowFocus: "always",
    queryFn: async () => {
      const all: SupportRow[] = [];
      const pageSize = 1000;
      for (let from = 0; ; from += pageSize) {
        const { data, error } = await supabase
          .from("support_assignments")
          .select("id, subject_id, helper_id, is_primary, start_date")
          .is("end_date", null)
          .order("subject_id", { ascending: true })
          .order("id", { ascending: true })
          .range(from, from + pageSize - 1);
        if (error) throw error;
        all.push(...(data ?? []));
        if ((data ?? []).length < pageSize) return all;
      }
    },
  });

  const map = useMemo(() => buildSupportMap(people, active.data ?? []), [people, active.data]);
  const cards = useMemo(() => (mode === "subject" ? subjectCards(map, filters) : helperCards(map, filters)), [map, mode, filters]);
  const update = (next: SupportFilters) => { setFilters(next); setShown(PAGE); };

  if (active.isLoading) return <Loading />;
  if (active.isError) return <p role="alert" className="text-sm text-destructive">Support relationships could not be loaded. Refresh and try again.</p>;

  return (
    <section className="space-y-4" aria-label="Support Relationships">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <div className="flex flex-wrap gap-2" role="group" aria-label="View support relationships">
          <Button size="sm" variant={mode === "subject" ? "default" : "outline"} aria-pressed={mode === "subject"} onClick={() => { setMode("subject"); setShown(PAGE); }}>By subject</Button>
          <Button size="sm" variant={mode === "helper" ? "default" : "outline"} aria-pressed={mode === "helper"} onClick={() => { setMode("helper"); setShown(PAGE); }}>By helper</Button>
        </div>
        <p className="text-xs text-muted-foreground">View only. Assignments are changed on the Support Assignments page.</p>
      </div>

      <div className="grid gap-2 sm:grid-cols-2 lg:grid-cols-[minmax(0,1fr)_13rem_13rem_auto]">
        <Input aria-label="Search by employee name" placeholder="Search by employee name" value={filters.search} onChange={(event) => update({ ...filters, search: event.target.value })} />
        <SearchSelect aria-label="Filter by subject role" noneLabel="All subject roles" value={filters.subjectRole}
          onChange={(subjectRole) => update({ ...filters, subjectRole })}
          options={SUPPORT_SUBJECT_ROLES.map((role) => ({ value: role, label: ROLE_LABELS[role] }))} />
        <SearchSelect aria-label="Filter by helper role" noneLabel="All helper roles" value={filters.helperRole}
          onChange={(helperRole) => update({ ...filters, helperRole })}
          options={SUPPORT_HELPER_ROLES.map((role) => ({ value: role, label: ROLE_LABELS[role] }))} />
        <Button variant="outline" onClick={() => update(NO_SUPPORT_FILTERS)} disabled={!hasSupportFilters(filters)}><RotateCcw /> Reset filters</Button>
      </div>

      <div className="flex flex-wrap items-center justify-between gap-x-6 gap-y-2 text-xs text-muted-foreground">
        <div className="flex flex-wrap items-center gap-x-5 gap-y-1">
          <span className="inline-flex items-center gap-2"><span className="inline-block h-0 w-6 border-t-2 border-dotted border-success" aria-hidden="true" /> Support relationship</span>
          <span className="inline-flex items-center gap-1"><Star className="size-3.5 fill-current text-warning" aria-hidden="true" /> Primary helper</span>
          <span aria-live="polite">
            {cards.length} {mode === "subject" ? (cards.length === 1 ? "subject" : "subjects") : (cards.length === 1 ? "helper" : "helpers")} · {map.total} active {map.total === 1 ? "relationship" : "relationships"}
          </span>
        </div>
        {mode === "subject" && (
          <div className="flex items-center gap-2">
            <Switch id="support-only-with-helpers" checked={filters.onlyWithHelpers} onCheckedChange={(onlyWithHelpers) => update({ ...filters, onlyWithHelpers })} />
            <Label htmlFor="support-only-with-helpers" className="text-xs font-normal text-foreground">Only subjects with active helpers</Label>
          </div>
        )}
      </div>

      {cards.length === 0 ? (
        <Empty>
          {hasSupportFilters(filters) ? "Nothing matches these filters."
            : mode === "subject" ? "No ADO, Agent or Company Manager users yet." : "No one is supporting a subject yet."}
        </Empty>
      ) : (
        <>
          <ul className="grid gap-3 xl:grid-cols-2">
            {cards.slice(0, shown).map((card) => (
              <RelationshipCard key={card.person.id} card={card} mode={mode} map={map} onSelect={(person, by) => setSelection({ person, by })} />
            ))}
          </ul>
          {cards.length > shown && (
            <div className="text-center">
              <Button variant="outline" onClick={() => setShown((current) => current + PAGE)}>Show more ({cards.length - shown} remaining)</Button>
            </div>
          )}
        </>
      )}

      {selection && <RelationshipDialog selection={selection} map={map} onClose={() => setSelection(null)} />}
    </section>
  );
}

function RelationshipCard({ card, mode, map, onSelect }: { card: SupportCard; mode: Mode; map: SupportMap; onSelect: (person: SupportPerson, by: Mode) => void }) {
  const { person, edges } = card;
  const label = person.full_name || person.email;
  const count = mode === "subject"
    ? `${edges.length} active ${edges.length === 1 ? "helper" : "helpers"}`
    : `Supports ${edges.length} ${edges.length === 1 ? "subject" : "subjects"}`;
  return (
    <li className="min-w-0 rounded-lg border border-border bg-card p-4" aria-label={`${label}, ${ROLE_LABELS[person.role]}`}>
      <div className="grid grid-cols-[minmax(0,1fr)_auto] items-start gap-3">
        <div className="min-w-0">
          <p className="truncate text-sm font-semibold">{label}</p>
          <p className="mt-1 flex flex-wrap items-center gap-2 text-xs text-muted-foreground">
            <span className="inline-flex rounded-sm bg-secondary px-2 py-0.5 text-secondary-foreground">{ROLE_LABELS[person.role]}</span>
            <span>{count}</span>
          </p>
        </div>
        <Button size="sm" variant="outline" className="shrink-0" onClick={() => onSelect(person, mode)}><History /> Details &amp; history</Button>
      </div>
      {edges.length === 0 ? <p className="mt-3 text-sm text-muted-foreground">No active helpers</p> : (
        <div className="mt-3">
          <p className="text-xs font-medium uppercase tracking-wide text-muted-foreground">{mode === "subject" ? "Supported by" : "Supports"}</p>
          <ul className="ml-2 mt-1 border-l-2 border-dotted border-success">
            {edges.map((edge) => {
              const otherId = mode === "subject" ? edge.helperId : edge.subjectId;
              return (
                <li key={edge.id} className="flex min-w-0 items-center gap-2 py-1">
                  <span className="h-0 w-4 shrink-0 border-t-2 border-dotted border-success" aria-hidden="true" />
                  <span className="flex min-w-0 flex-wrap items-center gap-x-2 gap-y-0.5 text-sm">
                    <span className="font-medium">{nameOf(map, otherId)}</span>
                    <span className="text-xs text-muted-foreground">{roleOf(map, otherId)}</span>
                    {edge.isPrimary && (
                      <span className="inline-flex items-center gap-1 rounded-sm bg-warning/15 px-2 py-0.5 text-xs font-medium text-warning-foreground">
                        <Star className="size-3 fill-current" aria-hidden="true" /> {mode === "subject" ? "Primary" : "Primary helper"}
                      </span>
                    )}
                  </span>
                </li>
              );
            })}
          </ul>
        </div>
      )}
    </li>
  );
}

function RelationshipDialog({ selection, map, onClose }: { selection: Selection; map: SupportMap; onClose: () => void }) {
  const { by, person } = selection;
  const [limit, setLimit] = useState(100);
  // Existing read functions; cached results refresh whenever this dialog is reopened.
  const current = useQuery({
    queryKey: ["support-relationships-current", by, person.id],
    staleTime: 60_000,
    refetchOnMount: "always",
    refetchOnWindowFocus: "always",
    queryFn: async () => {
      const { data, error } = by === "subject"
        ? await supabase.rpc("wifs_support_active_helpers", { _subject: person.id })
        : await supabase.rpc("wifs_support_active_subjects", { _helper: person.id });
      if (error) throw error;
      return data ?? [];
    },
  });
  const history = useQuery({
    queryKey: ["support-relationships-history", by, person.id, limit],
    staleTime: 60_000,
    refetchOnMount: "always",
    refetchOnWindowFocus: "always",
    queryFn: async () => {
      const { data, error } = await supabase.rpc("wifs_support_assignment_history", {
        ...(by === "subject" ? { _subject: person.id } : { _helper: person.id }), _limit: limit, _offset: 0,
      });
      if (error) throw error;
      return data ?? [];
    },
  });
  const who = (id: string) => `${nameOf(map, id)} (${roleOf(map, id)})`;
  return (
    <Dialog open onOpenChange={(open) => !open && onClose()}>
      <DialogContent className="max-h-[85vh] overflow-y-auto sm:max-w-2xl">
        <DialogHeader>
          <DialogTitle>{person.full_name || person.email}</DialogTitle>
          <DialogDescription>{ROLE_LABELS[person.role]} · {by === "subject" ? "helpers supporting this person" : "subjects this person supports"}</DialogDescription>
        </DialogHeader>

        <section aria-label="Active now" className="space-y-2">
          <h3 className="text-sm font-semibold">Active now</h3>
          {current.isLoading ? <Loading /> : current.isError ? <p role="alert" className="text-sm text-destructive">Active relationships could not be loaded.</p>
            : current.data?.length ? (
              <ul className="space-y-1 text-sm">
                {current.data.map((entry) => (
                  <li key={entry.id} className="flex flex-wrap items-center gap-2">
                    <span className="font-medium">{who(by === "subject" ? entry.helper_id : entry.subject_id)}</span>
                    <span className="text-xs text-muted-foreground">{entry.is_primary ? "Primary helper" : "Regular helper"} · since {entry.start_date}</span>
                  </li>
                ))}
              </ul>
            ) : <p className="text-sm text-muted-foreground">{by === "subject" ? "No active helpers" : "Not supporting anyone now"}</p>}
        </section>

        <section aria-label="Assignment history" className="space-y-2">
          <h3 className="text-sm font-semibold">Assignment history</h3>
          {history.isLoading ? <Loading /> : history.isError ? <p role="alert" className="text-sm text-destructive">Assignment history could not be loaded.</p>
            : history.data?.length ? (
              <ol className="space-y-3">
                {history.data.map((entry) => (
                  <li key={entry.id} className={`border-l-2 pl-3 text-sm ${entry.end_date ? "border-border" : "border-success"}`}>
                    <p className="flex flex-wrap items-center gap-2">
                      <StatusPill status={entry.end_date ? "CLOSED" : "ACTIVE"} />
                      <span className="text-xs text-muted-foreground">{entry.is_primary ? "Primary helper" : "Regular helper"}</span>
                    </p>
                    <dl className="mt-1 grid grid-cols-[auto_minmax(0,1fr)] gap-x-3 gap-y-0.5">
                      <dt className="text-xs text-muted-foreground">Subject</dt><dd>{who(entry.subject_id)}</dd>
                      <dt className="text-xs text-muted-foreground">Helper</dt><dd>{who(entry.helper_id)}</dd>
                      <dt className="text-xs text-muted-foreground">Start date</dt><dd>{entry.start_date}</dd>
                      <dt className="text-xs text-muted-foreground">End date</dt><dd>{entry.end_date ?? "— (still active)"}</dd>
                      <dt className="text-xs text-muted-foreground">Reason</dt><dd className="break-words">{entry.reason}</dd>
                      <dt className="text-xs text-muted-foreground">Created by</dt><dd>{nameOf(map, entry.created_by)}</dd>
                      {entry.end_date && (
                        <>
                          <dt className="text-xs text-muted-foreground">Closed by</dt>
                          <dd className="break-words">{nameOf(map, entry.ended_by)}{entry.end_reason ? ` — ${entry.end_reason}` : ""}</dd>
                        </>
                      )}
                    </dl>
                  </li>
                ))}
              </ol>
            ) : <Empty>No assignment history.</Empty>}
          {history.data && history.data.length === limit && limit < 500 && (
            <Button variant="outline" onClick={() => setLimit((value) => Math.min(value + 100, 500))}>Load more</Button>
          )}
        </section>
        <DialogFooter><Button variant="outline" onClick={onClose}>Close</Button></DialogFooter>
      </DialogContent>
    </Dialog>
  );
}
