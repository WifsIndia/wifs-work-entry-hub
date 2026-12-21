# Import work

## Phase 1: Admin Support Assignments

Completed: Support Assignments added to the Admin/Super Admin menu at /admin/support-assignments, using the existing screen and existing support functions; multi-helper add, change primary, by-helper view and history by subject or helper added. Checked with the Super Admin account and read-only fixtures; real add/remove/transfer/primary changes not exercised because no ADO, Agent, Company Manager or helper accounts exist.

## Phase 2: Organizational Reporting Hierarchy Tree

Completed: read-only Organizational Hierarchy page at /admin/org-hierarchy for Admin and Super Admin, below Support Assignments in the menu; tree from profiles.manager_id (primary) and employee_managers (additional), with search, role and reporting-manager filters, expand/collapse and a details dialog. Checked with the Super Admin account and read-only fixtures; not yet seen with real multi-level data because only one account exists.

## Phase 3: Support Relationships Visualization

Completed: Organizational Hierarchy now has two tabs, Reporting Hierarchy (unchanged) and a read-only Support Relationships view with By subject / By helper cards, name and role filters, an only-with-helpers switch, and active plus closed history per person through the existing read functions. Checked with the Super Admin account and read-only fixtures; not yet seen with real assignments because none exist.

## Phase 4: Reporting and support-based task permissions

Completed: task rules in the database now also follow active support assignments (view for helpers of a subject; create/edit for a WIFS Manager or Company Manager helping an ADO, toward that ADO's other helpers; create/edit for a Company Manager toward their own helpers). Reporting-based rules and task deletion unchanged. Tasks page offers the extra assignees the database allows. Checked: migration applied, 11 rule tests, Tasks page loads and the assignee list works for the Super Admin.

Open:
- Live check with real ADO, Company Manager, WIFS Manager and Employee accounts and real support assignments: waits on those accounts existing (none were created).
- Company Manager role has no Tasks permission; the owner chose to leave it off. Until it is switched on in Settings → Roles & Permissions, Company Managers cannot use the new task access.

Not started (by request): clear-primary.

## Phase 5: Final implementation cleanup

Completed: Admin and Super Admin Help now document Support Assignments and Organizational Hierarchy, including the Company Manager Tasks OFF default. The existing menu order was verified without navigation changes. Support Relationships refreshes active and history data when reopened or when the browser window regains focus, while tab switching still reuses cached data; 60-card Show More and history from both views are preserved. Preview checks used read-only fixtures and wrote no records; all 151 tests passed.

## Phase 10: Assign targets by user, role and company

Completed: new Assign Targets matrix module; New target dialog has an "Assign to" choice (Myself, Specific users, By role, Everyone, optional company) with a preview list and one target per person, skipping people who already have one; Admin-level delete of targets; Targets page filters (user, role, company, status, period, Personal/Assigned) and tidier layout.

Open:
- Assigning to other people was not tried live: only the Super Admin account exists and no companies.

## Phase 9: Personal targets

Completed: new Personal Targets matrix module; anyone with it can create a target for themselves and edit targets they created for themselves (Admin and Super Admin included); "New target" no longer depends on having team members, and with no team the owner is preselected and locked. Rules for other people's targets and progress counting unchanged.

Open:
- Other roles were not tried live: no other accounts exist yet.

## Phase 8: Customer family, document visibility, Customer Leads label

Completed: customers have optional personal details and a Family section (add a new or existing customer as a member, remove from family) governed by the new Customer Family matrix module; document folders and Home-level files have role and company visibility, inherited by subfolders and files; the leads module is labelled "Customer Leads". Checked live with the Super Admin account, then the test customers, folder and file were removed; 191 tests passed.

Open:
- Other roles' views (hidden documents, HR read-only personal details) were not tried live: no other accounts or companies exist yet.
- Stored files keep the earlier download rule; only the document list hides items by role and company (the request excluded other policies).

## Phase 7: Lead form company rules and Agent Leads

Completed: "Referred by" removed from the lead form (saved values kept); the lead form's company field shows only the user's attached companies (one = preselected and locked, Admin and Super Admin see all), categories and products follow the chosen company, and fields a role cannot use are hidden; new Agent Leads module with its page, sidebar entry and matrix row. Checked live with the Super Admin account; 180 tests passed.

Open:
- Lead sources are not linked to companies in the existing setup, so they are not narrowed by company.
- Locked single-company behaviour and non-admin roles were not tried live: no companies or other accounts exist yet.

## Phase 6: Attendance sessions and task filters

Completed: users with no office location assigned check in and out from anywhere with no location request (assigned users unchanged); Manage Employee Attendance has Add session, saving each session as its own entry, including on days with no attendance and past dates; Tasks has the "Awaiting response" status, quick filters (All, Upcoming, Due today, Overdue, Completed) with counts on the device's local date, and a "Self" assignee option at the top. Checked live with the Super Admin account, then the test attendance and task were removed; 167 tests passed.

Open:
- "Self" is shown to Admin and Super Admin only, because the task rules do not let other roles assign to themselves. Waits on the owner's answer about widening it.
- Saved sessions cannot be deleted from the editor (not requested); the record date is locked while a day has several saved sessions.

## Focused role corrections

Completed: Company Manager identity, main WIFS Manager label, Users role priority/display, and audience role selectors corrected. All 105 tests passed, including 25 focused regressions; preview labels and selectors checked with the existing account and read-only fixtures. No accounts, permissions, sidebar structure, reporting, or support logic changed.

Completed: original portal code imported; all source schema applied; private documents storage restored; build and 80 tests passed; main pages, work-entry CRUD, signed-out access and logout verified with a temporary test user.

Open — requires exports or user participation:
- Existing application records: CSV or JSON exports from the original project.
- Existing users: original IDs and email addresses, then verified-email/password setup and access to original records.
- Existing documents: original stored files and metadata.
- Cross-user privacy, emailed password recovery, and reminder delivery: verify with imported users and records.
- Publish and cut over once existing-data verification is complete.
