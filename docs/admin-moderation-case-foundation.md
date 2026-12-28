# HomaGram admin moderation case foundation

## Audit findings
- Existing admin tooling can review reported messages and writes admin audit entries.
- There is no admin conversation index or case-bound reader for full private conversation history.
- `user_activity_sessions` measures session duration/heartbeat; it is not a comprehensive user-event trail.
- Production schema compatibility was checked read-only against the HomaGram project: required conversation, member, message, report, and profile columns exist. No migration or private message content was read.
- The project is intentionally operating with one authorized admin account. The case workflow therefore uses a single-admin approval with mandatory documented reasons, report-backed case creation, a 24-hour access window, and immutable access logging.
- Private message and attachment RLS currently limits ordinary reads to conversation members. This design does not add an RLS bypass for general admins.

## Phase 1 scope
- Show an admin-only conversation index with metadata only: conversation kind/title, active member count, message count, last activity, and up to five participant labels. No message bodies or attachment URLs are returned.
- Add an activity-order index on `conversations(updated_at DESC, id)` so the paginated index can sort efficiently.
- Open a moderation case only from an existing user-submitted message report, with a specific category and documented reason.
- Require the sole authorized admin to explicitly approve or deny the case with a separate documented decision reason. Approval grants a maximum 24-hour review window.
- Full conversation text is returned only through the case reader while an approved case is active. Each read is written to an append-only access log.
- Closing a case revokes further message access.
- Case and access-log tables are in the private schema, have RLS enabled, and no direct client table grants.

## Explicit non-goals
- No unrestricted private-message browsing.
- No blanket content scanning or collection of private message bodies into analytics.
- No political viewpoint or vague "national security" classification. Categories are concrete abuse/safety issues.
- No automatic reading of view-once or deleted media; media review needs a separate, purpose-limited design and must preserve existing attachment expiry rules.
- No claims that session-duration tracking is a full activity history.

## Review items before migration
1. Verify function wrappers, schema usage, grants and security-definer behavior against the exact deployed migration history.
2. Validate the single-admin approval model, mandatory decision reason, short expiry, and append-only audit logging. This is a deliberate operating choice, not a bypass for non-admin users.
3. Add SQL tests for non-admin denial, single-admin approval with a documented decision reason, expiry enforcement, closed-case denial, and access-log insertion.
4. Add a trigger-backed security-event table for a minimal allowlist of events (message/attachment created, report submitted, account/security changes). Do not store message bodies.
5. Integrate the admin UI only after the DB API contract is verified.
6. Generate the final timestamped migration with the Supabase CLI and run advisors before any production application.
7. Keep the sole admin account protected with MFA and strong account security; never grant case RPC access to ordinary authenticated users.

## Status
This is a draft SQL proposal only. It has not been applied to any database and is not yet a production migration.

## Case queue API
- `admin_list_moderation_cases` returns case workflow metadata, creator/approver labels, expiry, and access-log count.
- It does not return message text, attachment paths, or media URLs.
- Status filtering is allowlisted and pagination is capped.

## Validation matrix
| Scenario | Expected result |
|---|---|
| Unauthenticated caller invokes any admin RPC | Denied |
| Authenticated non-admin invokes any admin RPC | Denied |
| Admin lists conversation index | Metadata only; bounded pagination |
| Admin opens case without an existing report | Denied |
| Sole authorized admin approves a report-backed case with a documented decision reason | Approved; access expires within 24 hours |
| Non-admin attempts to approve a case | Denied |
| Approved case expires | Message reader denies access |
| Case is closed | Message reader denies access immediately |
| Message reader is called | Access log row is written |
| Direct authenticated SELECT on private case/log tables | Denied |
| Non-allowlisted status/category/action supplied | Constraint or validation error |

The isolated PostgreSQL 16 fixture test passed on the earlier SQL revision (Actions run #12). The latest query optimization has not yet been rerun. This harness validates a minimal Supabase-shaped fixture, not the complete production schema.

## Security and query review (2026-12-28)
- Private RPC execution is explicitly revoked from `PUBLIC` and `anon`, then granted to `authenticated`; each RPC still performs its own admin check.
- Reading a case's messages is restricted to the sole authorized admin and only through an approved, unexpired, report-backed case.
- A report can open at most one moderation case (unique report index).
- Conversation deletion is restricted while a case exists, preserving the case and access-log audit trail.
- The conversation index now selects the requested conversation page first, then aggregates members and messages only for those conversations. This avoids grouping the full messages table on every paginated request.
- These source-level changes have not yet been executed against PostgreSQL. Syntax, grants, authorization behavior and query plans remain to be verified on the latest revision in a disposable test database.


## Live schema compatibility and advisor review (2026-12-28)
- Confirmed required columns on the live project: conversations `id/kind/title/created_at/updated_at`; members `conversation_id/user_id/left_at`; messages `id/conversation_id/sender_id/message_type/body/created_at/deleted_at`; reports `id/conversation_id`; profiles `id/username/display_name`.
- Confirmed `private.is_admin()` exists and the private schema is already usable by authenticated requests. Production admin roster count is one; the implementation intentionally uses the single-admin approval model.
- Existing conversation index did not cover `updated_at DESC, id`. Draft now adds a matching index.
- Participant preview is capped at five labels to avoid returning an unbounded array for large channels. Member count remains exact.
- Supabase advisor output includes pre-existing warnings for an anonymous-executable `public.record_reel_view`, several authenticated-executable SECURITY DEFINER public RPCs, and multiple tables with RLS enabled but no policies. These are outside this moderation change and must be audited separately; no existing functions or policies were changed here.
- The advisor also reports existing unindexed foreign keys and other performance findings; none were modified as part of this PR.
- The live schema check was read-only. No production DDL, message bodies, or media were accessed.


## Additional integrity hardening
- Case creation now joins `message_reports.message_id` to `messages.id` and verifies that the message belongs to the exact reported `conversation_id`. The live schema has separate foreign keys for these fields, so checking each FK independently would not prevent a mismatched report from opening a case against a different conversation.
- The isolated fixture now models the report-to-message foreign key and includes a deliberately mismatched report that must be rejected.
- The activity-order index and five-name participant preview are included in the draft. The new CI run must pass before these source changes are considered validated.
