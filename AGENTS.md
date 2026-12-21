<!-- LOVABLE:BEGIN -->
> [!IMPORTANT]
> This project is connected to [Lovable](https://lovable.dev). Avoid rewriting
> published git history — force pushing, or rebasing/amending/squashing commits
> that are already pushed — as it rewrites history on Lovable's side and the
> user will likely lose their project history.
>
> Commits you push to the connected branch sync back to Lovable and show up in
> the editor, so keep the branch in a working state.

## What Lovable manages

Rules outside this block are the project's own. Change the pieces below in
Lovable, not by hand. With the [Lovable MCP](https://mcp.lovable.dev)
connected, `send_message` asks Lovable to do it; otherwise ask the user to
use the editor.

- **Database.** Do not add or edit `supabase/migrations/` or `drizzle/`.
  Ask Lovable to change the schema.
- **Generated files.** Do not edit a file whose header says it is automatically
  generated.
- **AI gateway.** Keep model calls on Lovable's gateway, and keep
  `LOVABLE_API_KEY` out of browser code.
- **Connectors.** Lovable provides native connectors. `list_connectors` shows
  which are enabled; `get_connector_setup_url` only returns the dashboard link. When a
  connector is enabled, calls go through the connector gateway and need
  `LOVABLE_API_KEY`. When Lovable does not provide one, users can bring their
  own key and store it in Secrets.
- **Secrets.** Lovable manages them. Do not put secret values in the repo.
<!-- LOVABLE:END -->

## Import architecture
- Preserve the imported TanStack routes and role-checked operations; use this project’s Lovable Cloud clients and migration tools so the new project never reads the source database.
- Original SQL is archived under `.lovable/import-source/migrations` for source integrity tests; executable history is owned by Lovable’s migration tools.
- Task access is decided in the database (task policies and `guard_task_update`); support-based scope lives in the `wifs_task_support_*` functions, which read only the signed-in user's direct active `support_assignments`. Why: the Tasks page must never be the only gate. The applied SQL is kept at `.lovable/phase4/task_support_permissions.sql` for rule tests. Users with Tasks > Create may create and edit self-created, self-assigned tasks; extra assignees still require an existing reporting or support scope, with source SQL at `.lovable/phase6/task_self_assignment.sql`.
- Form company fields use `attachedCompanies`/`lockedCompanyId` in `src/lib/business.ts` with a server-computed `companyScope`; Agent Leads row access lives in the `agent_leads` policies (source SQL `.lovable/phase7/agent_leads.sql`). Why: one company rule for every form, and the page is never the only gate.
- Customer families are `customer_family_links` plus `customers.family_id`, kept in step by the link triggers; members are created through `wifs_add_family_member` (source SQL `.lovable/phase8/customer_family_documents.sql`). Document audience helpers live in `src/lib/documents.ts`. Why: family grouping and the single-company column must never be set by a page alone.
