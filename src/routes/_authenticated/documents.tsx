import { RequireModule } from "@/components/AppShell";
import { createFileRoute } from "@tanstack/react-router";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { useRef, useState } from "react";
import { toast } from "sonner";
import { ChevronRight, Download, Eye, FileText, Folder, FolderPlus, Loader2, Pencil, Search, Trash2, Upload } from "lucide-react";
import { supabase } from "@/integrations/supabase/client";
import { useAuth } from "@/lib/auth";
import { usePermission } from "@/lib/permissions";
import { pageHead } from "@/lib/meta";
import { formatDate } from "@/lib/format";
import { AccessDenied, Empty, Loading, PageHeader } from "@/components/AppShell";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Dialog, DialogContent, DialogFooter, DialogHeader, DialogTitle } from "@/components/ui/dialog";
import { AudienceFields, audienceError, audienceSummary, useCompanyNames, type Audience } from "@/components/AudienceFields";
import { EVERYONE, audienceColumns, descendantFolderIds, toAudience, type AudienceRow } from "@/lib/documents";

export const Route = createFileRoute("/_authenticated/documents")({
  head: () => pageHead("Documents", "Company policies and employee documents."),
  component: () => <RequireModule module="documents"><Page /></RequireModule>,
});

interface FolderRow extends AudienceRow {
  id: string;
  name: string;
  parent_id: string | null;
  company_id: string | null;
}
interface DocRow extends AudienceRow {
  id: string;
  name: string;
  folder_id: string | null;
  company_id: string | null;
  employee_id: string | null;
  file_path: string;
  mime_type: string | null;
  size_bytes: number;
  created_at: string;
  uploader: { full_name: string } | null;
}

const fmtSize = (b: number) =>
  b < 1024 ? `${b} B` : b < 1048576 ? `${(b / 1024).toFixed(1)} KB` : `${(b / 1048576).toFixed(1)} MB`;
const typeOf = (d: DocRow) => (d.name.includes(".") ? d.name.split(".").pop()!.toUpperCase() : d.mime_type ?? "File");

function Page() {
  const { user } = useAuth();
  const perm = usePermission("documents");
  const qc = useQueryClient();
  const [folderId, setFolderId] = useState<string | null>(null);
  const [search, setSearch] = useState("");
  const [folderDialog, setFolderDialog] = useState<FolderRow | "new" | null>(null);
  const [renameDoc, setRenameDoc] = useState<DocRow | null>(null);
  const [uploading, setUploading] = useState(false);
  const [uploadDialog, setUploadDialog] = useState(false);
  const [homeAudience, setHomeAudience] = useState<Audience>(EVERYONE);
  const fileRef = useRef<HTMLInputElement>(null);

  const folders = useQuery({
    queryKey: ["doc-folders", user?.id],
    enabled: !!user,
    queryFn: async () => ((await supabase.from("document_folders").select("id, name, parent_id, company_id, all_roles, target_roles, all_companies, company_ids").order("name")).data ?? []) as FolderRow[],
  });
  const docs = useQuery({
    queryKey: ["documents", user?.id],
    enabled: !!user,
    queryFn: async () =>
      ((
        await supabase
          .from("documents")
          .select("id, name, folder_id, company_id, all_roles, target_roles, all_companies, company_ids, employee_id, file_path, mime_type, size_bytes, created_at, uploader:profiles!documents_uploaded_by_fkey(full_name)")
          .order("created_at", { ascending: false })
      ).data ?? []) as unknown as DocRow[],
  });
  const companies = useCompanyNames();
  // Personal employee documents live in the employee profile, not the shared listing.
  const ownerDocs = (docs.data ?? []).filter((d) => !d.employee_id);
  const canUploadHere = perm.create;
  const visibleTo = (row: AudienceRow) => audienceSummary(toAudience(row), companies.data);

  const refresh = () => {
    qc.invalidateQueries({ queryKey: ["doc-folders"] });
    qc.invalidateQueries({ queryKey: ["documents"] });
  };

  const allFolders = folders.data ?? [];
  const current = allFolders.find((f) => f.id === folderId) ?? null;
  const trail: FolderRow[] = [];
  for (let f = current; f; f = allFolders.find((x) => x.id === f!.parent_id) ?? null) trail.unshift(f);

  const q = search.trim().toLowerCase();
  const subFolders = q ? [] : allFolders.filter((f) => f.parent_id === folderId);
  const files = ownerDocs.filter((d) => (q ? d.name.toLowerCase().includes(q) : d.folder_id === folderId));
  const folderPath = (id: string | null) => {
    const names: string[] = [];
    for (let f = allFolders.find((x) => x.id === id); f; f = allFolders.find((x) => x.id === f!.parent_id)) names.unshift(f.name);
    return names.join(" / ") || "Home";
  };

  const upload = async (list: FileList | null) => {
    if (!list?.length || !user) return;
    setUploading(true);
    // Files inside a folder take that folder's visibility; files at Home use what was chosen in the upload dialog.
    const audience = audienceColumns(current ? toAudience(current) : homeAudience);
    for (const file of Array.from(list)) {
      if (file.size > 20 * 1048576) {
        toast.error(`${file.name} is larger than 20 MB.`);
        continue;
      }
      const path = `${crypto.randomUUID()}/${file.name.replace(/[^\w.\- ]/g, "_")}`;
      const up = await supabase.storage.from("documents").upload(path, file, { contentType: file.type || undefined });
      if (up.error) {
        toast.error(`Could not upload ${file.name}.`);
        continue;
      }
      const { error } = await supabase.from("documents").insert({
        name: file.name,
        file_path: path,
        mime_type: file.type || null,
        size_bytes: file.size,
        folder_id: folderId,
        ...audience,
        employee_id: null,
        uploaded_by: user.id,
      });
      if (error) {
        await supabase.storage.from("documents").remove([path]);
        toast.error(`You are not allowed to add ${file.name} here.`);
      } else toast.success(`${file.name} uploaded`);
    }
    setUploading(false);
    if (fileRef.current) fileRef.current.value = "";
    refresh();
  };

  const openDoc = async (d: DocRow, download: boolean) => {
    const { data, error } = await supabase.storage
      .from("documents")
      .createSignedUrl(d.file_path, 120, download ? { download: d.name } : undefined);
    if (error || !data) return toast.error("You cannot open this document.");
    window.open(data.signedUrl, "_blank", "noopener");
  };

  const deleteDoc = async (d: DocRow) => {
    if (!window.confirm(`Delete "${d.name}"? This cannot be undone.`)) return;
    const { error } = await supabase.from("documents").delete().eq("id", d.id);
    if (error) return toast.error("You are not allowed to delete this document.");
    await supabase.storage.from("documents").remove([d.file_path]);
    toast.success("Document deleted");
    refresh();
  };

  const deleteFolder = async (f: FolderRow) => {
    if (!window.confirm(`Delete folder "${f.name}" and everything inside it?`)) return;
    const { error } = await supabase.from("document_folders").delete().eq("id", f.id);
    if (error) return toast.error("You are not allowed to delete this folder.");
    toast.success("Folder deleted");
    refresh();
  };

  if (!perm.view && !folders.isLoading && (folders.data?.length ?? 0) === 0 && (docs.data?.length ?? 0) === 0 && user) {
    // No documents permission at all
    return <AccessDenied />;
  }

  return (
    <div className="mx-auto max-w-5xl space-y-4">
      <PageHeader
        title="Documents"
        description="Company policies, forms and shared files."
        action={
          <div className="flex flex-wrap gap-2">
            {perm.create && (
              <Button variant="outline" onClick={() => setFolderDialog("new")}>
                <FolderPlus className="size-4" /> New folder
              </Button>
            )}
            {canUploadHere && (
              <Button onClick={() => (current ? fileRef.current?.click() : setUploadDialog(true))} disabled={uploading}>
                {uploading ? <Loader2 className="size-4 animate-spin" /> : <Upload className="size-4" />} Upload
              </Button>
            )}
            <input ref={fileRef} type="file" multiple hidden onChange={(e) => upload(e.target.files)} />
          </div>
        }
      />


      <div className="grid min-w-0 gap-3 sm:grid-cols-2">
        <div className="relative min-w-0">
          <Search className="absolute left-3 top-1/2 size-4 -translate-y-1/2 text-muted-foreground" />
          <Input className="pl-9" placeholder="Search all documents" value={search} onChange={(e) => setSearch(e.target.value)} />
        </div>
      </div>

      {!q && (
        <nav className="flex flex-wrap items-center gap-1 text-sm">
          <button className="font-medium text-primary hover:underline" onClick={() => setFolderId(null)}>
            Home
          </button>
          {trail.map((f) => (
            <span key={f.id} className="flex min-w-0 max-w-full items-center gap-1">
              <ChevronRight className="size-3 text-muted-foreground" />
              <button className="min-w-0 break-words text-left font-medium text-primary hover:underline" onClick={() => setFolderId(f.id)}>
                {f.name}
              </button>
            </span>
          ))}
        </nav>
      )}

      <div className="rounded-xl border border-border bg-card">
        {folders.isLoading || docs.isLoading ? (
          <Loading />
        ) : subFolders.length === 0 && files.length === 0 ? (
          <Empty>{q ? "No documents match your search." : "This folder is empty."}</Empty>
        ) : (
          <ul className="divide-y divide-border">
            {subFolders.map((f) => (
              <li key={f.id} className="grid grid-cols-[minmax(0,1fr)_auto_auto] items-center gap-1 px-4 py-3 sm:gap-3">
                <button className="flex min-w-0 flex-1 items-center gap-3 text-left" onClick={() => setFolderId(f.id)}>
                  <Folder className="size-5 shrink-0 text-primary" />
                  <span className="truncate font-medium">{f.name}</span>
                  <span className="hidden min-w-0 truncate rounded-full bg-muted px-2 py-0.5 text-xs text-muted-foreground sm:inline">{visibleTo(f)}</span>
                </button>
                {perm.edit && (
                  <Button size="icon" variant="ghost" aria-label="Edit folder" onClick={() => setFolderDialog(f)}>
                    <Pencil className="size-4" />
                  </Button>
                )}
                {perm.delete && (
                  <Button size="icon" variant="ghost" aria-label="Delete folder" onClick={() => deleteFolder(f)}>
                    <Trash2 className="size-4" />
                  </Button>
                )}
              </li>
            ))}
            {files.map((d) => (
              <li key={d.id} className="grid grid-cols-[auto_minmax(0,1fr)] items-center gap-2 px-4 py-3 sm:flex sm:gap-3">
                <FileText className="size-5 shrink-0 text-muted-foreground" />
                <div className="min-w-0 flex-1">
                  <p className="truncate font-medium">{d.name}</p>
                  <p className="text-xs text-muted-foreground">
                    {typeOf(d)} · {fmtSize(d.size_bytes)} · {d.uploader?.full_name ?? "—"} · {formatDate(d.created_at)}
                    {q && ` · ${folderPath(d.folder_id)}`}
                  </p>
                  <p className="mt-1"><span className="inline-block max-w-full truncate rounded-full bg-muted px-2 py-0.5 align-bottom text-xs text-muted-foreground">{visibleTo(d)}</span></p>
                </div>
                <div className="col-start-2 flex flex-wrap gap-1 sm:ml-auto sm:shrink-0">
                <Button size="icon" variant="ghost" aria-label="Open" onClick={() => openDoc(d, false)}>
                  <Eye className="size-4" />
                </Button>
                <Button size="icon" variant="ghost" aria-label="Download" onClick={() => openDoc(d, true)}>
                  <Download className="size-4" />
                </Button>
                {perm.edit && (
                  <Button size="icon" variant="ghost" aria-label="Rename or move" onClick={() => setRenameDoc(d)}>
                    <Pencil className="size-4" />
                  </Button>
                )}
                {perm.delete && (
                  <Button size="icon" variant="ghost" aria-label="Delete" onClick={() => deleteDoc(d)}>
                    <Trash2 className="size-4" />
                  </Button>
                )}
                </div>
              </li>
            ))}
          </ul>
        )}
      </div>

      {folderDialog && (
        <FolderDialog
          folder={folderDialog === "new" ? null : folderDialog}
          parent={current}
          folders={allFolders}
          companies={companies.data}
          onClose={() => setFolderDialog(null)}
          onSaved={refresh}
        />
      )}
      {uploadDialog && (
        <Dialog open onOpenChange={(o) => !o && setUploadDialog(false)}>
          <DialogContent>
            <DialogHeader>
              <DialogTitle>Upload to Home</DialogTitle>
            </DialogHeader>
            <AudienceFields value={homeAudience} onChange={setHomeAudience} />
            <DialogFooter>
              <Button variant="outline" onClick={() => setUploadDialog(false)}>
                Cancel
              </Button>
              <Button
                onClick={() => {
                  const problem = audienceError(homeAudience);
                  if (problem) return toast.error(problem);
                  setUploadDialog(false);
                  fileRef.current?.click();
                }}
              >
                <Upload className="size-4" /> Choose files
              </Button>
            </DialogFooter>
          </DialogContent>
        </Dialog>
      )}
      {renameDoc && (
        <DocDialog doc={renameDoc} folders={allFolders} folderPath={folderPath} onClose={() => setRenameDoc(null)} onSaved={refresh} />
      )}
    </div>
  );
}

function FolderDialog({
  folder,
  parent,
  folders,
  companies,
  onClose,
  onSaved,
}: {
  folder: FolderRow | null;
  parent: FolderRow | null;
  folders: FolderRow[];
  companies: { id: string; name: string }[] | undefined;
  onClose: () => void;
  onSaved: () => void;
}) {
  const { user } = useAuth();
  const [name, setName] = useState(folder?.name ?? "");
  // A subfolder always has its parent's visibility; only a top-level folder chooses its own.
  const [audience, setAudience] = useState<Audience>(parent ? toAudience(parent) : folder ? toAudience(folder) : EVERYONE);
  const [saving, setSaving] = useState(false);

  const save = async () => {
    if (!name.trim()) return toast.error("Folder name is required.");
    const problem = parent ? null : audienceError(audience);
    if (problem) return toast.error(problem);
    setSaving(true);
    const columns = audienceColumns(audience);
    let error: unknown;
    if (folder) {
      ({ error } = await supabase.from("document_folders").update({ name: name.trim(), ...columns }).eq("id", folder.id));
      // The folder's visibility applies to every subfolder and every file inside it.
      const below = descendantFolderIds(folders, folder.id);
      if (!error && below.length) ({ error } = await supabase.from("document_folders").update(columns).in("id", below));
      if (!error) ({ error } = await supabase.from("documents").update(columns).in("folder_id", [folder.id, ...below]).is("employee_id", null));
    } else {
      ({ error } = await supabase.from("document_folders").insert({
        name: name.trim(),
        parent_id: parent?.id ?? null,
        ...columns,
        created_by: user!.id,
      }));
    }
    setSaving(false);
    onSaved();
    if (error) return toast.error("You are not allowed to do this.");
    toast.success(folder ? "Folder updated" : "Folder created");
    onClose();
  };

  return (
    <Dialog open onOpenChange={(o) => !o && onClose()}>
      <DialogContent>
        <DialogHeader>
          <DialogTitle>{folder ? "Edit folder" : "New folder"}</DialogTitle>
        </DialogHeader>
        <div className="space-y-3">
          <div className="space-y-1.5">
            <Label>Name</Label>
            <Input value={name} onChange={(e) => setName(e.target.value)} maxLength={120} autoFocus />
          </div>
          {parent ? (
            <div className="space-y-1 rounded-lg border border-border p-3 text-sm">
              <p className="font-medium">Who can see this</p>
              <p>{audienceSummary(audience, companies)}</p>
              <p className="text-xs text-muted-foreground">Same as the folder "{parent.name}". Change it on the top-level folder.</p>
            </div>
          ) : (
            <AudienceFields value={audience} onChange={setAudience} />
          )}
        </div>
        <DialogFooter>
          <Button variant="outline" onClick={onClose}>
            Cancel
          </Button>
          <Button onClick={save} disabled={saving}>
            {saving && <Loader2 className="size-4 animate-spin" />} Save
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}

function DocDialog({
  doc,
  folders,
  folderPath,
  onClose,
  onSaved,
}: {
  doc: DocRow;
  folders: FolderRow[];
  folderPath: (id: string | null) => string;
  onClose: () => void;
  onSaved: () => void;
}) {
  const [name, setName] = useState(doc.name);
  const [folder, setFolder] = useState(doc.folder_id ?? "");
  const [saving, setSaving] = useState(false);
  const save = async () => {
    if (!name.trim()) return toast.error("Name is required.");
    setSaving(true);
    const target = folders.find((f) => f.id === folder);
    const { error } = await supabase
      .from("documents")
      .update({ name: name.trim(), folder_id: folder || null, ...(target ? audienceColumns(toAudience(target)) : {}) })
      .eq("id", doc.id);
    setSaving(false);
    if (error) return toast.error("You are not allowed to do this.");
    toast.success("Document updated");
    onSaved();
    onClose();
  };
  return (
    <Dialog open onOpenChange={(o) => !o && onClose()}>
      <DialogContent>
        <DialogHeader>
          <DialogTitle>Rename or move document</DialogTitle>
        </DialogHeader>
        <div className="space-y-3">
          <div className="space-y-1.5">
            <Label>Name</Label>
            <Input value={name} onChange={(e) => setName(e.target.value)} maxLength={255} />
          </div>
          <div className="space-y-1.5">
            <Label>Folder</Label>
            <select
              className="h-9 w-full rounded-md border border-input bg-background px-3 text-sm"
              value={folder}
              onChange={(e) => setFolder(e.target.value)}
            >
              <option value="">Home</option>
              {folders.map((f) => (
                <option key={f.id} value={f.id}>
                  {folderPath(f.id)}
                </option>
              ))}
            </select>
          </div>
        </div>
        <DialogFooter>
          <Button variant="outline" onClick={onClose}>
            Cancel
          </Button>
          <Button onClick={save} disabled={saving}>
            {saving && <Loader2 className="size-4 animate-spin" />} Save
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}
