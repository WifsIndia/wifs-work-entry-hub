# Import work

## Phase 1: Admin Support Assignments

Completed: Support Assignments added to the Admin/Super Admin menu at /admin/support-assignments, using the existing screen and existing support functions; multi-helper add, change primary, by-helper view and history by subject or helper added. Checked with the Super Admin account and read-only fixtures; real add/remove/transfer/primary changes not exercised because no ADO, Agent, Company Manager or helper accounts exist.

Not started (by request): Organizational Hierarchy Tree, Task Permission Integration, clear-primary.

## Focused role corrections

Completed: Company Manager identity, main WIFS Manager label, Users role priority/display, and audience role selectors corrected. All 105 tests passed, including 25 focused regressions; preview labels and selectors checked with the existing account and read-only fixtures. No accounts, permissions, sidebar structure, reporting, or support logic changed.

Completed: original portal code imported; all source schema applied; private documents storage restored; build and 80 tests passed; main pages, work-entry CRUD, signed-out access and logout verified with a temporary test user.

Open — requires exports or user participation:
- Existing application records: CSV or JSON exports from the original project.
- Existing users: original IDs and email addresses, then verified-email/password setup and access to original records.
- Existing documents: original stored files and metadata.
- Cross-user privacy, emailed password recovery, and reminder delivery: verify with imported users and records.
- Publish and cut over once existing-data verification is complete.
