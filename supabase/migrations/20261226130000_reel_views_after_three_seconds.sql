-- Count one view for each playback session after the client confirms 3 seconds of playback.
-- Playback tokens are random, account-independent idempotency keys; no viewer identity is stored.
alter table public.posts
  add column if not exists view_count bigint not null default 0;

alter table public.posts
  drop constraint if exists posts_view_count_nonnegative;
alter table public.posts
  add constraint posts_view_count_nonnegative check (view_count >= 0);

create table if not exists public.reel_view_events (
  post_id uuid not null references public.posts(id) on delete cascade,
  playback_token uuid not null,
  created_at timestamptz not null default now(),
  primary key (post_id, playback_token)
);

alter table public.reel_view_events enable row level security;
revoke all on table public.reel_view_events from public, anon, authenticated;

create or replace function public.record_reel_view(
  p_post_id uuid,
  p_playback_token uuid
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count bigint;
  v_inserted integer;
begin
  if p_post_id is null or p_playback_token is null then
    raise exception 'Invalid reel view event';
  end if;

  select p.view_count
    into v_count
    from public.posts p
   where p.id = p_post_id
     and p.is_reel = true
     and p.is_public = true;

  if not found then
    raise exception 'Public reel not found';
  end if;

  insert into public.reel_view_events (post_id, playback_token)
  values (p_post_id, p_playback_token)
  on conflict (post_id, playback_token) do nothing;

  get diagnostics v_inserted = row_count;

  if v_inserted = 1 then
    update public.posts
       set view_count = view_count + 1
     where id = p_post_id
    returning view_count into v_count;
  else
    select p.view_count
      into v_count
      from public.posts p
     where p.id = p_post_id;
  end if;

  return coalesce(v_count, 0);
end;
$$;

revoke all on function public.record_reel_view(uuid, uuid) from public;
grant execute on function public.record_reel_view(uuid, uuid) to anon, authenticated;
