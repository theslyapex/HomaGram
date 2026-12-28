-- Two-person synchronized Reels watch sessions.
-- All mutations go through authenticated RPCs; clients receive state through RLS-protected reads.
create table if not exists public.reel_watch_sessions (
  id uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  invited_by uuid not null references auth.users(id) on delete cascade,
  invited_user_id uuid not null references auth.users(id) on delete cascade,
  status text not null default 'pending'
    check (status in ('pending','active','ended','expired')),
  current_post_id uuid references public.posts(id) on delete set null,
  playback_position_ms bigint not null default 0 check (playback_position_ms >= 0),
  is_playing boolean not null default false,
  event_sequence bigint not null default 0 check (event_sequence >= 0),
  end_reason text,
  created_at timestamptz not null default now(),
  started_at timestamptz,
  ended_at timestamptz,
  last_activity_at timestamptz not null default now(),
  expires_at timestamptz not null default (now() + interval '2 minutes'),
  constraint reel_watch_distinct_users check (invited_by <> invited_user_id),
  constraint reel_watch_end_state check (
    (status in ('pending','active') and ended_at is null)
    or (status in ('ended','expired') and ended_at is not null)
  )
);
create index if not exists reel_watch_sessions_inviter_active_idx
  on public.reel_watch_sessions(invited_by, status, created_at desc);
create index if not exists reel_watch_sessions_invitee_active_idx
  on public.reel_watch_sessions(invited_user_id, status, created_at desc);

create table if not exists public.reel_watch_session_members (
  session_id uuid not null references public.reel_watch_sessions(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  member_role text not null check (member_role in ('host','guest')),
  accepted_at timestamptz,
  left_at timestamptz,
  shared_like_consent_at timestamptz,
  primary key (session_id, user_id),
  constraint reel_watch_member_consent_requires_acceptance
    check (shared_like_consent_at is null or accepted_at is not null)
);
create index if not exists reel_watch_members_user_active_idx
  on public.reel_watch_session_members(user_id, session_id)
  where left_at is null;

create table if not exists public.reel_watch_session_events (
  id uuid primary key default gen_random_uuid(),
  session_id uuid not null references public.reel_watch_sessions(id) on delete cascade,
  event_sequence bigint not null,
  client_event_id uuid not null,
  actor_id uuid not null references auth.users(id) on delete cascade,
  event_type text not null check (event_type in
    ('next','previous','play','pause','seek','shared_like','reaction','watch_comment','member_left','session_ended')),
  post_id uuid references public.posts(id) on delete set null,
  payload jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  unique (session_id, event_sequence),
  unique (session_id, client_event_id)
);
create index if not exists reel_watch_events_session_sequence_idx
  on public.reel_watch_session_events(session_id, event_sequence);

create table if not exists public.reel_watch_session_reels (
  session_id uuid not null references public.reel_watch_sessions(id) on delete cascade,
  post_id uuid not null references public.posts(id) on delete cascade,
  first_seen_at timestamptz not null default now(),
  last_seen_at timestamptz not null default now(),
  max_position_ms bigint not null default 0 check (max_position_ms >= 0),
  primary key (session_id, post_id)
);

create table if not exists public.reel_watch_shared_likes (
  session_id uuid not null references public.reel_watch_sessions(id) on delete cascade,
  post_id uuid not null references public.posts(id) on delete cascade,
  initiated_by uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (session_id, post_id)
);

alter table public.reel_watch_sessions enable row level security;
alter table public.reel_watch_session_members enable row level security;
alter table public.reel_watch_session_events enable row level security;
alter table public.reel_watch_session_reels enable row level security;
alter table public.reel_watch_shared_likes enable row level security;

revoke all on public.reel_watch_sessions, public.reel_watch_session_members,
  public.reel_watch_session_events, public.reel_watch_session_reels,
  public.reel_watch_shared_likes from public, anon, authenticated;
grant select on public.reel_watch_sessions, public.reel_watch_session_members,
  public.reel_watch_session_events, public.reel_watch_session_reels,
  public.reel_watch_shared_likes to authenticated;

create or replace function private.is_reel_watch_member(p_session_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.reel_watch_session_members m
    where m.session_id = p_session_id
      and m.user_id = (select auth.uid())
      and m.accepted_at is not null
      and m.left_at is null
  );
$$;
revoke all on function private.is_reel_watch_member(uuid) from public, anon;
grant usage on schema private to authenticated;
grant execute on function private.is_reel_watch_member(uuid) to authenticated;

create or replace function private.is_reel_watch_participant(p_session_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.reel_watch_session_members m
    where m.session_id = p_session_id
      and m.user_id = (select auth.uid())
      and m.accepted_at is not null
  );
$$;

create or replace function private.can_read_reel_watch_session(p_session_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select private.is_reel_watch_participant(p_session_id)
    or exists (
      select 1 from public.reel_watch_sessions s
      where s.id = p_session_id and s.status = 'pending'
        and (s.invited_user_id = (select auth.uid()) or s.invited_by = (select auth.uid()))
    );
$$;

revoke all on function private.is_reel_watch_participant(uuid) from public, anon;
revoke all on function private.can_read_reel_watch_session(uuid) from public, anon;
grant execute on function private.is_reel_watch_participant(uuid) to authenticated;
grant execute on function private.can_read_reel_watch_session(uuid) to authenticated;

create policy "Watch session participants can read sessions"
on public.reel_watch_sessions for select to authenticated
using (private.can_read_reel_watch_session(id));

create policy "Watch session participants can read membership"
on public.reel_watch_session_members for select to authenticated
using (private.can_read_reel_watch_session(session_id));

create policy "Watch session participants can read events"
on public.reel_watch_session_events for select to authenticated
using (private.is_reel_watch_participant(session_id));

create policy "Watch session participants can read reel history"
on public.reel_watch_session_reels for select to authenticated
using (private.is_reel_watch_participant(session_id));

create policy "Watch session participants can read shared likes"
on public.reel_watch_shared_likes for select to authenticated
using (private.is_reel_watch_participant(session_id));

create or replace function private.create_reel_watch_invite(p_conversation_id uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_peer uuid;
  v_session_id uuid;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  if not exists (
    select 1 from public.conversations c
    where c.id = p_conversation_id and c.kind = 'direct'
  ) then raise exception 'Direct conversation required'; end if;

  if (select count(*) from public.conversation_members cm
      where cm.conversation_id = p_conversation_id and cm.left_at is null) <> 2
  then raise exception 'Conversation must have exactly two active members'; end if;

  if not exists (
    select 1 from public.conversation_members cm
    where cm.conversation_id = p_conversation_id
      and cm.user_id = v_uid and cm.left_at is null
  ) then raise exception 'Not an active conversation member'; end if;

  select cm.user_id into v_peer
  from public.conversation_members cm
  where cm.conversation_id = p_conversation_id
    and cm.user_id <> v_uid and cm.left_at is null
  limit 1;

  if v_peer is null then raise exception 'Conversation peer not found'; end if;
  if exists (
    select 1 from public.user_blocks b
    where (b.blocker_id = v_uid and b.blocked_id = v_peer)
       or (b.blocker_id = v_peer and b.blocked_id = v_uid)
  ) then raise exception 'Watch session unavailable'; end if;

  -- Serialize invitation creation for both users to avoid parallel active sessions.
  perform pg_advisory_xact_lock(hashtext(least(v_uid::text, v_peer::text)));
  perform pg_advisory_xact_lock(hashtext(greatest(v_uid::text, v_peer::text)));

  if exists (
    select 1 from public.reel_watch_sessions s
    where s.status in ('pending','active') and s.expires_at > now()
      and (s.invited_by in (v_uid, v_peer) or s.invited_user_id in (v_uid, v_peer))
  ) then raise exception 'One participant already has a pending or active watch session'; end if;

  insert into public.reel_watch_sessions
    (conversation_id, invited_by, invited_user_id)
  values (p_conversation_id, v_uid, v_peer)
  returning id into v_session_id;

  insert into public.reel_watch_session_members
    (session_id, user_id, member_role, accepted_at, shared_like_consent_at)
  values (v_session_id, v_uid, 'host', now(), now());

  insert into public.reel_watch_session_members
    (session_id, user_id, member_role)
  values (v_session_id, v_peer, 'guest');

  return v_session_id;
end;
$$;

create or replace function private.accept_reel_watch_invite(p_session_id uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_session public.reel_watch_sessions%rowtype;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  select * into v_session from public.reel_watch_sessions
    where id = p_session_id for update;
  if not found or v_session.invited_user_id <> v_uid
     or v_session.status <> 'pending' or v_session.expires_at <= now()
  then raise exception 'Invitation is no longer available'; end if;

  if exists (
    select 1 from public.user_blocks b
    where (b.blocker_id = v_uid and b.blocked_id = v_session.invited_by)
       or (b.blocker_id = v_session.invited_by and b.blocked_id = v_uid)
  ) then raise exception 'Watch session unavailable'; end if;
  if not exists (
    select 1 from public.conversation_members cm
    where cm.conversation_id = v_session.conversation_id
      and cm.user_id = v_uid and cm.left_at is null
  ) or not exists (
    select 1 from public.conversation_members cm
    where cm.conversation_id = v_session.conversation_id
      and cm.user_id = v_session.invited_by and cm.left_at is null
  ) then raise exception 'Conversation membership changed'; end if;

  update public.reel_watch_session_members
    set accepted_at = now(), shared_like_consent_at = now()
    where session_id = p_session_id and user_id = v_uid and left_at is null;
  if not found then raise exception 'Invitation member record missing'; end if;

  update public.reel_watch_sessions
    set status = 'active', started_at = now(),
        expires_at = now() + interval '2 hours',
        last_activity_at = now()
    where id = p_session_id;

  return p_session_id;
end;
$$;

create or replace function private.respond_reel_watch_invite(
  p_session_id uuid,
  p_accept boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  if p_accept then
    perform private.accept_reel_watch_invite(p_session_id);
    return;
  end if;
  update public.reel_watch_sessions
    set status = 'ended', ended_at = now(), end_reason = 'declined',
        last_activity_at = now()
    where id = p_session_id and invited_user_id = v_uid and status = 'pending';
  if not found then raise exception 'Invitation is no longer available'; end if;
end;
$$;

create or replace function private.set_reel_watch_state(
  p_session_id uuid,
  p_client_event_id uuid,
  p_event_type text,
  p_post_id uuid default null,
  p_position_ms bigint default 0
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_session public.reel_watch_sessions%rowtype;
  v_next_sequence bigint;
  v_is_playing boolean;
  v_position_ms bigint;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  if p_client_event_id is null or p_event_type not in ('next','previous','play','pause','seek')
     or coalesce(p_position_ms, 0) < 0
  then raise exception 'Invalid playback event'; end if;

  select * into v_session from public.reel_watch_sessions
    where id = p_session_id for update;
  if not found or v_session.status <> 'active'
     or not private.is_reel_watch_member(p_session_id)
  then raise exception 'Active watch session required'; end if;
  if v_session.expires_at <= now() then
    update public.reel_watch_sessions
      set status = 'expired', ended_at = now(), end_reason = 'lease_expired',
          is_playing = false, event_sequence = event_sequence + 1
      where id = p_session_id
      returning event_sequence into v_next_sequence;
    insert into public.reel_watch_session_events
      (session_id, event_sequence, client_event_id, actor_id, event_type, post_id, payload)
    values (p_session_id, v_next_sequence, gen_random_uuid(), v_uid,
            'session_ended', v_session.current_post_id,
            jsonb_build_object('reason', 'lease_expired'));
    return -1;
  end if;

  select e.event_sequence into v_next_sequence
    from public.reel_watch_session_events e
    where e.session_id = p_session_id and e.client_event_id = p_client_event_id;
  if found then return v_next_sequence; end if;

  if p_event_type in ('next','previous') then
    if p_post_id is null or not exists (
      select 1 from public.posts p
      where p.id = p_post_id and p.is_reel = true and p.is_public = true
    ) then raise exception 'Public reel not found'; end if;
    if exists (
      select 1 from public.posts p
      join public.user_blocks b
        on (
          (b.blocker_id in (v_session.invited_by, v_session.invited_user_id)
            and b.blocked_id = p.author_id)
          or
          (b.blocked_id in (v_session.invited_by, v_session.invited_user_id)
            and b.blocker_id = p.author_id)
        )
      where p.id = p_post_id
    ) then raise exception 'Reel unavailable'; end if;
  end if;

  v_is_playing := case
    when p_event_type = 'play' then true
    when p_event_type = 'pause' then false
    else v_session.is_playing
  end;
  v_position_ms := coalesce(p_position_ms, v_session.playback_position_ms);

  v_next_sequence := v_session.event_sequence + 1;
  update public.reel_watch_sessions
    set current_post_id = coalesce(p_post_id, current_post_id),
        playback_position_ms = v_position_ms,
        is_playing = v_is_playing,
        event_sequence = v_next_sequence,
        last_activity_at = now(),
        expires_at = now() + interval '2 hours'
    where id = p_session_id;

  if coalesce(p_post_id, v_session.current_post_id) is not null then
    insert into public.reel_watch_session_reels
      (session_id, post_id, last_seen_at, max_position_ms)
    values (p_session_id, coalesce(p_post_id, v_session.current_post_id), now(),
            v_position_ms)
    on conflict (session_id, post_id) do update
      set last_seen_at = excluded.last_seen_at,
          max_position_ms = greatest(public.reel_watch_session_reels.max_position_ms,
                                    excluded.max_position_ms);
  end if;

  insert into public.reel_watch_session_events
    (session_id, event_sequence, client_event_id, actor_id, event_type, post_id, payload)
  values (
    p_session_id, v_next_sequence, p_client_event_id, v_uid, p_event_type,
    coalesce(p_post_id, v_session.current_post_id),
    jsonb_build_object('position_ms', v_position_ms, 'is_playing', v_is_playing)
  );

  return v_next_sequence;
end;
$$;

create or replace function private.create_reel_watch_shared_like(
  p_session_id uuid,
  p_post_id uuid
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_session public.reel_watch_sessions%rowtype;
  v_inserted integer;
  v_next_sequence bigint;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  select * into v_session from public.reel_watch_sessions
    where id = p_session_id for update;
  if not found or v_session.status <> 'active'
     or not private.is_reel_watch_member(p_session_id)
  then raise exception 'Active watch session required'; end if;
  if v_session.expires_at <= now() then
    update public.reel_watch_sessions
      set status = 'expired', ended_at = now(), end_reason = 'lease_expired',
          is_playing = false, event_sequence = event_sequence + 1
      where id = p_session_id
      returning event_sequence into v_next_sequence;
    insert into public.reel_watch_session_events
      (session_id, event_sequence, client_event_id, actor_id, event_type, post_id, payload)
    values (p_session_id, v_next_sequence, gen_random_uuid(), v_uid,
            'session_ended', v_session.current_post_id,
            jsonb_build_object('reason', 'lease_expired'));
    return false;
  end if;

  if exists (
    select 1 from public.reel_watch_session_members m
    where m.session_id = p_session_id
      and (m.accepted_at is null or m.left_at is not null or m.shared_like_consent_at is null)
  ) then raise exception 'Both participants must consent to shared likes'; end if;

  if not exists (
    select 1 from public.posts p
    where p.id = p_post_id and p.is_reel = true and p.is_public = true
  ) then raise exception 'Public reel not found'; end if;
  if exists (
    select 1 from public.posts p
    join public.user_blocks b
      on (b.blocker_id = v_session.invited_by and b.blocked_id = p.author_id)
      or (b.blocker_id = p.author_id and b.blocked_id = v_session.invited_by)
      or (b.blocker_id = v_session.invited_user_id and b.blocked_id = p.author_id)
      or (b.blocker_id = p.author_id and b.blocked_id = v_session.invited_user_id)
    where p.id = p_post_id
  ) then raise exception 'Reel unavailable'; end if;

  insert into public.reel_watch_shared_likes(session_id, post_id, initiated_by)
  values (p_session_id, p_post_id, v_uid)
  on conflict (session_id, post_id) do nothing;
  get diagnostics v_inserted = row_count;
  if v_inserted = 0 then return false; end if;

  insert into public.post_likes(post_id, user_id)
  values (p_post_id, v_session.invited_by), (p_post_id, v_session.invited_user_id)
  on conflict (post_id, user_id) do nothing;

  update public.reel_watch_sessions
    set event_sequence = event_sequence + 1, last_activity_at = now(),
        expires_at = now() + interval '2 hours'
    where id = p_session_id
    returning event_sequence into v_next_sequence;

  insert into public.reel_watch_session_events
    (session_id, event_sequence, client_event_id, actor_id, event_type, post_id, payload)
  values (
    p_session_id, v_next_sequence, gen_random_uuid(), v_uid, 'shared_like', p_post_id,
    jsonb_build_object('participants', jsonb_build_array(v_session.invited_by, v_session.invited_user_id))
  );

  return true;
end;
$$;

alter table public.post_comments
  add column if not exists watch_session_id uuid
  references public.reel_watch_sessions(id) on delete set null;
create index if not exists post_comments_watch_session_idx
  on public.post_comments(watch_session_id)
  where watch_session_id is not null;

create or replace function private.create_reel_watch_comment(
  p_session_id uuid,
  p_post_id uuid,
  p_body text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_session public.reel_watch_sessions%rowtype;
  v_comment_id uuid;
  v_sequence bigint;
  v_body text := btrim(coalesce(p_body, ''));
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  if length(v_body) < 1 or length(v_body) > 2000 then
    raise exception 'Comment must contain 1 to 2000 characters';
  end if;
  select * into v_session from public.reel_watch_sessions
    where id = p_session_id for update;
  if not found or v_session.status <> 'active'
     or not private.is_reel_watch_member(p_session_id)
     or v_session.expires_at <= now()
  then raise exception 'Active watch session required'; end if;
  if v_session.current_post_id is distinct from p_post_id
     or not exists (
       select 1 from public.posts p
       where p.id = p_post_id and p.is_reel = true and p.is_public = true
     )
  then raise exception 'Current public Reel required'; end if;
  if exists (
    select 1 from public.posts p
    join public.user_blocks b
      on (b.blocker_id = v_session.invited_by and b.blocked_id = p.author_id)
      or (b.blocker_id = p.author_id and b.blocked_id = v_session.invited_by)
      or (b.blocker_id = v_session.invited_user_id and b.blocked_id = p.author_id)
      or (b.blocker_id = p.author_id and b.blocked_id = v_session.invited_user_id)
    where p.id = p_post_id
  ) then raise exception 'Reel unavailable'; end if;

  insert into public.post_comments(post_id, user_id, body, watch_session_id)
  values (p_post_id, v_uid, v_body, p_session_id)
  returning id into v_comment_id;

  update public.reel_watch_sessions
    set event_sequence = event_sequence + 1,
        last_activity_at = now(),
        expires_at = now() + interval '2 hours'
    where id = p_session_id
    returning event_sequence into v_sequence;

  insert into public.reel_watch_session_events
    (session_id, event_sequence, client_event_id, actor_id, event_type, post_id, payload)
  values (
    p_session_id, v_sequence, gen_random_uuid(), v_uid, 'watch_comment',
    p_post_id, jsonb_build_object('comment_id', v_comment_id)
  );
  return v_comment_id;
end;
$$;

create or replace function private.send_reel_watch_reaction(
  p_session_id uuid,
  p_emoji text
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_session public.reel_watch_sessions%rowtype;
  v_sequence bigint;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  if p_emoji not in ('❤️','😂','🔥','😮','👏','🥰') then
    raise exception 'Unsupported reaction';
  end if;
  select * into v_session from public.reel_watch_sessions
    where id = p_session_id for update;
  if not found or v_session.status <> 'active'
     or not private.is_reel_watch_member(p_session_id)
     or v_session.expires_at <= now()
  then raise exception 'Active watch session required'; end if;

  update public.reel_watch_sessions
    set event_sequence = event_sequence + 1,
        last_activity_at = now(),
        expires_at = now() + interval '2 hours'
    where id = p_session_id
    returning event_sequence into v_sequence;

  insert into public.reel_watch_session_events
    (session_id, event_sequence, client_event_id, actor_id, event_type, post_id, payload)
  values (
    p_session_id, v_sequence, gen_random_uuid(), v_uid, 'reaction',
    v_session.current_post_id, jsonb_build_object('emoji', p_emoji)
  );
  return v_sequence;
end;
$$;

create or replace function private.end_reel_watch_session(
  p_session_id uuid,
  p_reason text default 'left'
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_session public.reel_watch_sessions%rowtype;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  select * into v_session from public.reel_watch_sessions
    where id = p_session_id for update;
  if not found or not private.is_reel_watch_member(p_session_id)
     or v_session.status not in ('pending','active')
  then raise exception 'Watch session unavailable'; end if;

  update public.reel_watch_session_members
    set left_at = now()
    where session_id = p_session_id and user_id = v_uid and left_at is null;

  update public.reel_watch_sessions
    set status = 'ended', ended_at = now(),
        end_reason = case when p_reason in ('left','cancelled','declined') then p_reason else 'left' end,
        is_playing = false, last_activity_at = now()
    where id = p_session_id;

  update public.reel_watch_sessions
    set event_sequence = event_sequence + 1
    where id = p_session_id
    returning event_sequence into v_session.event_sequence;

  insert into public.reel_watch_session_events
    (session_id, event_sequence, client_event_id, actor_id, event_type, post_id, payload)
  values (p_session_id, v_session.event_sequence, gen_random_uuid(), v_uid,
          'session_ended', v_session.current_post_id,
          jsonb_build_object('reason', p_reason));
end;
$$;

create or replace function private.end_reel_watch_sessions_on_block()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_session record;
  v_sequence bigint;
begin
  for v_session in
    select s.id, s.invited_by, s.invited_user_id, s.current_post_id
    from public.reel_watch_sessions s
    where s.status in ('pending','active')
      and (
        (s.invited_by = new.blocker_id and s.invited_user_id = new.blocked_id)
        or (s.invited_by = new.blocked_id and s.invited_user_id = new.blocker_id)
      )
    for update
  loop
    update public.reel_watch_sessions
      set status = 'ended', ended_at = now(), end_reason = 'blocked',
          is_playing = false, last_activity_at = now(),
          event_sequence = event_sequence + 1
      where id = v_session.id
      returning event_sequence into v_sequence;

    insert into public.reel_watch_session_events
      (session_id, event_sequence, client_event_id, actor_id, event_type, post_id, payload)
    values (
      v_session.id, v_sequence, gen_random_uuid(), new.blocker_id,
      'session_ended', v_session.current_post_id,
      jsonb_build_object('reason', 'blocked')
    );
  end loop;
  return new;
end;
$$;

revoke all on function private.end_reel_watch_sessions_on_block() from public, anon;

drop trigger if exists end_reel_watch_sessions_after_block on public.user_blocks;
create trigger end_reel_watch_sessions_after_block
after insert on public.user_blocks
for each row execute function private.end_reel_watch_sessions_on_block();

-- Public RPC wrappers are SECURITY INVOKER; privileged checks live in private functions.
create or replace function public.create_reel_watch_invite(p_conversation_id uuid)
returns uuid language sql security invoker set search_path = ''
as $$ select private.create_reel_watch_invite(p_conversation_id); $$;

create or replace function public.respond_reel_watch_invite(p_session_id uuid, p_accept boolean)
returns void language sql security invoker set search_path = ''
as $$ select private.respond_reel_watch_invite(p_session_id, p_accept); $$;

create or replace function public.set_reel_watch_state(
  p_session_id uuid, p_client_event_id uuid, p_event_type text,
  p_post_id uuid default null, p_position_ms bigint default 0
)
returns bigint language sql security invoker set search_path = ''
as $$ select private.set_reel_watch_state(p_session_id, p_client_event_id, p_event_type, p_post_id, p_position_ms); $$;

create or replace function public.create_reel_watch_shared_like(p_session_id uuid, p_post_id uuid)
returns boolean language sql security invoker set search_path = ''
as $$ select private.create_reel_watch_shared_like(p_session_id, p_post_id); $$;

create or replace function public.create_reel_watch_comment(
  p_session_id uuid, p_post_id uuid, p_body text
)
returns uuid language sql security invoker set search_path = ''
as $$ select private.create_reel_watch_comment(p_session_id, p_post_id, p_body); $$;

create or replace function public.send_reel_watch_reaction(
  p_session_id uuid, p_emoji text
)
returns bigint language sql security invoker set search_path = ''
as $$ select private.send_reel_watch_reaction(p_session_id, p_emoji); $$;

create or replace function public.end_reel_watch_session(p_session_id uuid, p_reason text default 'left')
returns void language sql security invoker set search_path = ''
as $$ select private.end_reel_watch_session(p_session_id, p_reason); $$;

revoke all on function private.create_reel_watch_invite(uuid) from public, anon;
revoke all on function private.accept_reel_watch_invite(uuid) from public, anon;
revoke all on function private.respond_reel_watch_invite(uuid, boolean) from public, anon;
revoke all on function private.set_reel_watch_state(uuid, uuid, text, uuid, bigint) from public, anon;
revoke all on function private.create_reel_watch_shared_like(uuid, uuid) from public, anon;
revoke all on function private.end_reel_watch_session(uuid, text) from public, anon;
revoke all on function private.send_reel_watch_reaction(uuid, text) from public, anon;
revoke all on function private.create_reel_watch_comment(uuid, uuid, text) from public, anon;
grant execute on function private.create_reel_watch_invite(uuid) to authenticated;
grant execute on function private.accept_reel_watch_invite(uuid) to authenticated;
grant execute on function private.respond_reel_watch_invite(uuid, boolean) to authenticated;
grant execute on function private.set_reel_watch_state(uuid, uuid, text, uuid, bigint) to authenticated;
grant execute on function private.create_reel_watch_shared_like(uuid, uuid) to authenticated;
grant execute on function private.end_reel_watch_session(uuid, text) to authenticated;
grant execute on function private.send_reel_watch_reaction(uuid, text) to authenticated;
grant execute on function private.create_reel_watch_comment(uuid, uuid, text) to authenticated;

revoke all on function public.create_reel_watch_invite(uuid) from public, anon;
revoke all on function public.respond_reel_watch_invite(uuid, boolean) from public, anon;
revoke all on function public.set_reel_watch_state(uuid, uuid, text, uuid, bigint) from public, anon;
revoke all on function public.create_reel_watch_shared_like(uuid, uuid) from public, anon;
revoke all on function public.end_reel_watch_session(uuid, text) from public, anon;
revoke all on function public.send_reel_watch_reaction(uuid, text) from public, anon;
revoke all on function public.create_reel_watch_comment(uuid, uuid, text) from public, anon;
grant execute on function public.create_reel_watch_invite(uuid) to authenticated;
grant execute on function public.respond_reel_watch_invite(uuid, boolean) to authenticated;
grant execute on function public.set_reel_watch_state(uuid, uuid, text, uuid, bigint) to authenticated;
grant execute on function public.create_reel_watch_shared_like(uuid, uuid) to authenticated;
grant execute on function public.end_reel_watch_session(uuid, text) to authenticated;
grant execute on function public.send_reel_watch_reaction(uuid, text) to authenticated;
grant execute on function public.create_reel_watch_comment(uuid, uuid, text) to authenticated;

do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'reel_watch_sessions'
  ) then
    alter publication supabase_realtime add table public.reel_watch_sessions;
  end if;
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'reel_watch_session_events'
  ) then
    alter publication supabase_realtime add table public.reel_watch_session_events;
  end if;
end;
$$;
