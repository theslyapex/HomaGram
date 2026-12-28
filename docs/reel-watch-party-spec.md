# HomaGram — Two-person synchronized Reels watching

## Product decisions (approved 2026-12-28)

- Voice calling: excluded from v1.
- Likes: shared. Either participant can like the current Reel; the backend records a like for both accounts and stores the watch-session provenance.
- Playback control: both participants may navigate and control playback.
- History: enabled for both participants.
- Session size: exactly two users.
- Comments: a comment remains authored by the account that submitted it. The watch-session label is provenance, not co-authorship. A joint comment is not part of v1.
- Shared likes are an explicit part of the invite acceptance disclosure. Both participants consent before the session becomes active.

## User journey

1. From a direct conversation, a user starts a watch invitation.
2. The other participant receives an invitation explaining synchronized playback and shared likes.
3. Accepting the invitation records shared-like consent and activates the session. Declining or expiry closes the invitation.
4. Both participants enter the Reels viewer. The existing public Reels feed and its content eligibility rules remain the source of content.
5. Either participant may move to the next/previous Reel, play, pause, or seek. Both clients converge on the server-authoritative state.
6. Either participant may create a shared like. A single session/Reel ledger row makes this idempotent and creates post_likes rows for both users.
7. Either participant may leave. The session ends, playback stops, and history remains available to both.

## Data model

- reel_watch_sessions: invitation/session lifecycle and authoritative playback snapshot.
- reel_watch_session_members: the two participants, acceptance, departure, and explicit shared-like consent.
- reel_watch_session_events: ordered, idempotent event log keyed by (session, sequence) and client event UUID.
- reel_watch_session_reels: per-session watch history and furthest playback position per Reel.
- reel_watch_shared_likes: one shared-like ledger entry per session/Reel; links the shared action to its initiator.

## Synchronization protocol

- Every mutating request uses an authenticated RPC. Clients never write session state or event rows directly.
- The database locks the session row, validates active membership, checks the client event UUID for duplicates, increments the sequence, writes the snapshot and event atomically.
- Clients subscribe to RLS-protected Postgres Changes for the session snapshot and ordered events. On reconnect they reload the snapshot and any later events.
- Navigation events carry the target public Reel ID. Playback events carry position in milliseconds. The database rejects invalid event types, negative positions, non-public/non-Reel targets, and unavailable sessions.
- Clients ignore duplicate or stale sequence numbers. The server sequence, not local wall-clock time, determines ordering.
- Video position updates are throttled (target: every 2–3 seconds and on pause/seek/navigation) to avoid excessive writes. Clients apply small drift correction and seek only when drift exceeds a configurable threshold.
- Reels are cursor-paginated and bounded in memory; prefetch only the current and a small number of upcoming videos.

## Shared likes

- Shared likes require both members to have accepted and recorded consent.
- A unique (session_id, post_id) ledger row prevents duplicate likes from simultaneous taps.
- The backend inserts post_likes for both participants with conflict-safe semantics. Existing personal likes are preserved.
- The ledger is the provenance marker for UI labels such as «لایک‌شده در تماشای دونفره».
- v1 is intentionally additive: it does not automatically remove a participant's pre-existing personal like. Shared unlike semantics are deferred to a separately designed flow.

## Security and privacy

- Only the two users who are active members of the originating direct conversation may create/accept a session.
- Block relationships prevent invitations and make the session unavailable.
- Direct table writes are revoked; authenticated users receive only RLS-protected reads. Mutations run through private, auth-checked functions exposed by narrow SECURITY INVOKER RPC wrappers.
- Pending invitations are readable only by their intended recipient and inviter. Active session state, events, history, and shared-like provenance are readable only by accepted members.
- No audio capture, voice calling, third participant, broad admin visibility, or private-content bypass is introduced.
- Existing public Reel eligibility and reporting controls remain in force.

## Failure handling and lifecycle

- Pending invitations expire after two minutes.
- Active sessions have a bounded two-hour lease, refreshed by valid activity. Expired or ended sessions are not mutable.
- Reconnect reloads the authoritative session snapshot; it does not blindly replay local optimistic state.
- Duplicate client event IDs are idempotent.
- If a participant leaves or the session ends, playback is stopped for both. History is retained.
- Network failures show a reconnecting state and preserve the last known snapshot without claiming that a remote action succeeded.

## Implementation phases

1. Database foundation and Dart RPC/Realtime service (this branch).
2. Invitation UI inside direct chat, including the shared-like consent disclosure.
3. Synchronized Reels viewer with two-way controls and bounded feed pagination.
4. Shared chat overlay, reactions, session history UI, and polish.
5. Security/SQL integration tests, Flutter analyze/tests, CI, then review. Production migration and app release remain separate approvals.
