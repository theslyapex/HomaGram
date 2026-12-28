\set ON_ERROR_STOP on

create role anon nologin;
create role authenticated nologin;

create schema auth;
create schema private;

create function auth.uid()
returns uuid
language sql
stable
as $$
  select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid;
$$;
grant usage on schema auth to authenticated;
grant execute on function auth.uid() to authenticated;

create table auth.users (
  id uuid primary key
);
create table public.conversations (
  id uuid primary key,
  kind text not null
);
create table public.conversation_members (
  conversation_id uuid not null references public.conversations(id),
  user_id uuid not null references auth.users(id),
  left_at timestamptz,
  primary key (conversation_id, user_id)
);
create table public.user_blocks (
  blocker_id uuid not null references auth.users(id),
  blocked_id uuid not null references auth.users(id),
  primary key (blocker_id, blocked_id)
);
create table public.posts (
  id uuid primary key,
  author_id uuid not null references auth.users(id),
  is_reel boolean not null,
  is_public boolean not null
);
create table public.post_likes (
  post_id uuid not null references public.posts(id),
  user_id uuid not null references auth.users(id),
  created_at timestamptz not null default now(),
  primary key (post_id, user_id)
);
create table public.post_comments (
  id uuid primary key default gen_random_uuid(),
  post_id uuid not null references public.posts(id),
  user_id uuid not null references auth.users(id),
  parent_id uuid,
  body text,
  watch_session_id uuid,
  created_at timestamptz not null default now()
);
grant select on public.conversations, public.conversation_members,
  public.user_blocks, public.posts, public.post_likes to authenticated;

create publication supabase_realtime;

insert into auth.users(id) values
  ('10000000-0000-4000-8000-000000000001'),
  ('10000000-0000-4000-8000-000000000002'),
  ('10000000-0000-4000-8000-000000000003');

insert into public.conversations(id, kind)
values ('20000000-0000-4000-8000-000000000001', 'direct');

insert into public.conversation_members(conversation_id, user_id) values
  ('20000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001'),
  ('20000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000002');

insert into public.posts(id, author_id, is_reel, is_public)
values (
  '30000000-0000-4000-8000-000000000001',
  '10000000-0000-4000-8000-000000000003',
  true,
  true
);

\ir supabase/migrations/20261228170000_reel_watch_party_foundation.sql

set role authenticated;
select set_config('request.jwt.claim.sub', '10000000-0000-4000-8000-000000000001', false);
select public.create_reel_watch_invite(
  '20000000-0000-4000-8000-000000000001'
) as session_id \gset
select set_config('test.session_id', :'session_id', false);

-- The intended invitee can read the pending invitation; an unrelated user cannot.
select set_config('request.jwt.claim.sub', '10000000-0000-4000-8000-000000000002', false);
do $$
begin
  if (select count(*) from public.reel_watch_sessions
      where id = current_setting('test.session_id')::uuid and status = 'pending') <> 1 then
    raise exception 'Invitee could not read their pending invitation';
  end if;
end;
$$;

select public.respond_reel_watch_invite(current_setting('test.session_id')::uuid, true);

-- Either participant can control playback, and the database assigns ordered events.
select public.set_reel_watch_state(
  current_setting('test.session_id')::uuid,
  '40000000-0000-4000-8000-000000000001',
  'next',
  '30000000-0000-4000-8000-000000000001',
  0
);

-- A single action creates likes for both accounts, and a duplicate is idempotent.
select public.create_reel_watch_shared_like(
  current_setting('test.session_id')::uuid,
  '30000000-0000-4000-8000-000000000001'
);
select public.send_reel_watch_reaction(
  current_setting('test.session_id')::uuid, '🔥'
);
select public.create_reel_watch_comment(
  current_setting('test.session_id')::uuid,
  '30000000-0000-4000-8000-000000000001',
  'نظر آزمایشی از تماشای دونفره'
);
do $$
begin
  if (select count(*) from public.post_likes
      where post_id = '30000000-0000-4000-8000-000000000001') <> 2 then
    raise exception 'Shared like was not written for both users';
  end if;
  if (select count(*) from public.reel_watch_shared_likes
      where session_id = current_setting('test.session_id')::uuid) <> 1 then
    raise exception 'Shared-like provenance ledger missing or duplicated';
  end if;
  if (select count(*) from public.reel_watch_session_events
      where session_id = current_setting('test.session_id')::uuid) <> 4 then
    raise exception 'Expected navigation, shared-like, reaction and comment events';
  end if;
  if not exists (
    select 1 from public.post_comments
    where post_id = '30000000-0000-4000-8000-000000000001'
      and user_id = '10000000-0000-4000-8000-000000000002'
      and watch_session_id = current_setting('test.session_id')::uuid
      and body = 'نظر آزمایشی از تماشای دونفره'
  ) then
    raise exception 'Watch comment author or session provenance was not preserved';
  end if;
  if public.create_reel_watch_shared_like(
      current_setting('test.session_id')::uuid,
      '30000000-0000-4000-8000-000000000001'
  ) then
    raise exception 'Duplicate shared like should be idempotent';
  end if;
end;
$$;

select public.end_reel_watch_session(current_setting('test.session_id')::uuid, 'left');

-- Accepted participants retain access to the shared history after leaving.
do $$
begin
  if (select count(*) from public.reel_watch_session_reels
      where session_id = current_setting('test.session_id')::uuid) <> 1 then
    raise exception 'Watch history was not retained for participants';
  end if;
  if has_table_privilege('authenticated', 'public.reel_watch_sessions', 'INSERT') then
    raise exception 'Authenticated users must not write session rows directly';
  end if;
end;
$$;

select set_config('request.jwt.claim.sub', '10000000-0000-4000-8000-000000000003', false);
do $$
begin
  if (select count(*) from public.reel_watch_sessions
      where id = current_setting('test.session_id')::uuid) <> 0 then
    raise exception 'Unrelated user can read a watch session';
  end if;
end;
$$;


-- A new block immediately terminates a pending or active watch session.
select set_config('request.jwt.claim.sub', '10000000-0000-4000-8000-000000000001', false);
select public.create_reel_watch_invite(
  '20000000-0000-4000-8000-000000000001'
) as blocked_session_id \gset
select set_config('test.blocked_session_id', :'blocked_session_id', false);
select set_config('request.jwt.claim.sub', '10000000-0000-4000-8000-000000000002', false);
select public.respond_reel_watch_invite(current_setting('test.blocked_session_id')::uuid, true);
reset role;
insert into public.user_blocks(blocker_id, blocked_id)
values (
  '10000000-0000-4000-8000-000000000001',
  '10000000-0000-4000-8000-000000000002'
);
set role authenticated;
select set_config('request.jwt.claim.sub', '10000000-0000-4000-8000-000000000001', false);
do $$
begin
  if not exists (
    select 1 from public.reel_watch_sessions
    where id = current_setting('test.blocked_session_id')::uuid
      and status = 'ended' and end_reason = 'blocked' and is_playing = false
  ) then
    raise exception 'Blocking a participant did not immediately end the watch session';
  end if;
end;
$$;

reset role;
