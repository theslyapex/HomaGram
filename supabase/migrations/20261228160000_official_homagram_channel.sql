-- Official HomaGram channel: verified identity and mandatory membership.
alter table public.channels
  add column if not exists is_verified boolean not null default false,
  add column if not exists is_system_channel boolean not null default false;

update public.channels
set is_verified = true,
    is_system_channel = true
where slug = 'homagram';

-- New profiles are automatically enrolled in the official channel.
create or replace function private.ensure_official_homagram_channel_membership()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  insert into public.conversation_members as existing(conversation_id, user_id, role, joined_at, left_at)
  select ch.conversation_id, new.id, 'member', now(), null
  from public.channels ch
  where ch.slug = 'homagram'
    and ch.is_system_channel = true
  on conflict (conversation_id, user_id)
  do update set
    joined_at = case
      when existing.left_at is null
        then existing.joined_at
      else now()
    end,
    left_at = null;

  return new;
end;
$function$;

revoke all on function private.ensure_official_homagram_channel_membership() from public, anon, authenticated;

drop trigger if exists profiles_join_official_homagram_channel on public.profiles;
create trigger profiles_join_official_homagram_channel
after insert on public.profiles
for each row
execute function private.ensure_official_homagram_channel_membership();

-- Enroll every existing account and reactivate any previous membership.
insert into public.conversation_members as existing(conversation_id, user_id, role, joined_at, left_at)
select ch.conversation_id, p.id, 'member', now(), null
from public.channels ch
cross join public.profiles p
where ch.slug = 'homagram'
  and ch.is_system_channel = true
on conflict (conversation_id, user_id)
do update set
  joined_at = case
    when existing.left_at is null
      then existing.joined_at
    else now()
  end,
  left_at = null;

-- Enforce the no-leave rule at the database layer, including RPC/admin paths
-- that attempt to mark an active system-channel membership as left.
create or replace function private.prevent_official_channel_leave()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if old.left_at is null
     and new.left_at is not null
     and exists (
       select 1
       from public.channels ch
       where ch.conversation_id = old.conversation_id
         and ch.is_system_channel = true
     ) then
    raise exception 'Membership in the official HomaGram channel is required'
      using errcode = '42501';
  end if;

  return new;
end;
$function$;

revoke all on function private.prevent_official_channel_leave() from public, anon, authenticated;

drop trigger if exists prevent_official_channel_leave on public.conversation_members;
create trigger prevent_official_channel_leave
before update of left_at on public.conversation_members
for each row
execute function private.prevent_official_channel_leave();

-- Keep the official handle and verification state reserved for system migrations.
create or replace function private.protect_official_homagram_channel()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if tg_op = 'DELETE' then
    if old.is_system_channel = true then
      raise exception 'The official HomaGram channel cannot be deleted'
        using errcode = '42501';
    end if;
    return old;
  end if;

  if old.is_system_channel = true
     and (
       new.slug is distinct from old.slug
       or new.is_system_channel is distinct from true
       or new.is_verified is distinct from true
     ) then
    raise exception 'The official HomaGram channel identity is reserved'
      using errcode = '42501';
  end if;

  return new;
end;
$function$;

revoke all on function private.protect_official_homagram_channel() from public, anon, authenticated;

drop trigger if exists protect_official_homagram_channel_update on public.channels;
create trigger protect_official_homagram_channel_update
before update of slug, is_system_channel, is_verified on public.channels
for each row
execute function private.protect_official_homagram_channel();

drop trigger if exists protect_official_homagram_channel_delete on public.channels;
create trigger protect_official_homagram_channel_delete
before delete on public.channels
for each row
execute function private.protect_official_homagram_channel();

-- Include channel verification in the public discovery RPC response.
drop function if exists public.search_public_communities(text, text, integer, integer);
drop function if exists private.search_public_communities_impl(text, text, integer, integer);

create function private.search_public_communities_impl(
  p_query text default '',
  p_kind text default 'all',
  p_limit integer default 30,
  p_offset integer default 0
)
returns table(
  conversation_id uuid,
  kind text,
  title text,
  slug text,
  description text,
  member_count bigint,
  is_member boolean,
  is_verified boolean,
  created_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_actor uuid := (select auth.uid());
  v_query text := translate(lower(btrim(coalesce(p_query, ''))), '%_', '');
  v_kind text := lower(coalesce(p_kind, 'all'));
begin
  if v_actor is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;
  if char_length(v_query) > 80 then
    raise exception 'Search query is too long' using errcode = '22023';
  end if;
  if v_kind not in ('all', 'group', 'channel') then
    raise exception 'Invalid community type' using errcode = '22023';
  end if;

  return query
  select
    c.id,
    c.kind,
    coalesce(c.title, ''),
    case when c.kind = 'channel' then ch.slug else c.public_slug end,
    case when c.kind = 'channel' then ch.description else c.description end,
    count(cm.user_id)::bigint,
    coalesce(bool_or(cm.user_id = v_actor), false),
    case when c.kind = 'channel' then coalesce(ch.is_verified, false) else false end,
    c.created_at
  from public.conversations c
  left join public.channels ch on ch.conversation_id = c.id
  left join public.conversation_members cm
    on cm.conversation_id = c.id and cm.left_at is null
  where (
      (c.kind = 'group' and c.is_public = true and c.public_slug is not null)
      or (c.kind = 'channel' and ch.is_public = true)
    )
    and (v_kind = 'all' or c.kind = v_kind)
    and (
      v_query = ''
      or c.title ilike '%' || v_query || '%'
      or (case when c.kind = 'channel' then ch.slug else c.public_slug end)
        ilike '%' || v_query || '%'
      or (case when c.kind = 'channel' then ch.description else c.description end)
        ilike '%' || v_query || '%'
    )
  group by c.id, c.kind, c.title, c.created_at,
    ch.slug, ch.description, ch.is_verified, c.public_slug, c.description
  order by count(cm.user_id) desc, c.created_at desc
  limit greatest(1, least(coalesce(p_limit, 30), 50))
  offset greatest(coalesce(p_offset, 0), 0);
end;
$function$;

revoke all on function private.search_public_communities_impl(text, text, integer, integer)
  from public, anon;
grant execute on function private.search_public_communities_impl(text, text, integer, integer)
  to authenticated;

create function public.search_public_communities(
  p_query text default '',
  p_kind text default 'all',
  p_limit integer default 30,
  p_offset integer default 0
)
returns table(
  conversation_id uuid,
  kind text,
  title text,
  slug text,
  description text,
  member_count bigint,
  is_member boolean,
  is_verified boolean,
  created_at timestamptz
)
language sql
stable
set search_path = ''
as $function$
  select * from private.search_public_communities_impl(p_query, p_kind, p_limit, p_offset);
$function$;

revoke all on function public.search_public_communities(text, text, integer, integer)
  from public, anon;
grant execute on function public.search_public_communities(text, text, integer, integer)
  to authenticated;
