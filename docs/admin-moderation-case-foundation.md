# HomaGram admin moderation case foundation

## Audit findings
- Existing admin tooling can review reported messages and writes admin audit entries.
- There is no admin conversation index or case-bound reader for full private conversation history.
- `user_activity_sessions` measures session duration/heartbeat; it is not a comprehensive user-event trail.
- Private message and attachment RLS currently limits ordinary reads to conversation members. This design does not add an RLS bypass for general admins.

## Phase 1 scope
- Show an admin-only conversation index with metadata only: conversation kind/title, active member count, message count, last activity, and participant labels. No message bodies or attachment URLs are returned.
- Open a moderation case only from an existing user-submitted message report, with a specific category and documented reason.
- Require a different admin to approve or deny the case. Approval grants a maximum 24-hour review window.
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
2. Confirm two-person approval is operationally possible with the current admin roster. If not, add a narrowly scoped owner role / documented emergency procedure rather than self-approval.
3. Add SQL tests for non-admin denial, creator self-approval denial, expiry enforcement, closed-case denial, and access-log insertion.
4. Add a trigger-backed security-event table for a minimal allowlist of events (message/attachment created, report submitted, account/security changes). Do not store message bodies.
5. Integrate the admin UI only after the DB API contract is verified.
6. Generate the final timestamped migration with the Supabase CLI and run advisors before any production application.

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
| Case creator attempts to approve own case | Denied |
| Different admin approves with a reason | Approved, expiry set to 24 hours |
| Approved case expires | Message reader denies access |
| Case is closed | Message reader denies access immediately |
| Message reader is called | Access log row is written |
| Direct authenticated SELECT on private case/log tables | Denied |
| Non-allowlisted status/category/action supplied | Constraint or validation error |

The isolated PostgreSQL 16 fixture test passed on the earlier SQL revision (Actions run #12). The latest query optimization has not yet been rerun. This harness validates a minimal Supabase-shaped fixture, not the complete production schema.

## Security and query review (2026-12-28)
- Private RPC execution is explicitly revoked from `PUBLIC` and `anon`, then granted to `authenticated`; each RPC still performs its own admin check.
- Reading a case's messages is restricted to the case creator and the independent approver, not every admin.
- A report can open at most one moderation case (unique report index).
- Conversation deletion is restricted while a case exists, preserving the case and access-log audit trail.
- The conversation index now selects the requested conversation page first, then aggregates members and messages only for those conversations. This avoids grouping the full messages table on every paginated request.
- These source-level changes have not yet been executed against PostgreSQL. Syntax, grants, authorization behavior and query plans remain to be verified on the latest revision in a disposable test database.
