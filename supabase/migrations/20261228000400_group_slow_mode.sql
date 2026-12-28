alter table public.conversations
  add column if not exists slow_mode_seconds integer not null default 0;

alter table public.conversations
  drop constraint if exists conversations_slow_mode_seconds_check;
alter table public.conversations
  add constraint conversations_slow_mode_seconds_check
  check (slow_mode_seconds in (0, 5, 10, 15, 30, 60));

create index if not exists messages_group_slow_mode_lookup_idx
  on public.messages (conversation_id, sender_id, created_at desc);

create or replace function private.enforce_group_slow_mode_before_insert()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_kind text;
  v_slow_mode_seconds integer;
  v_actor_role text;
  v_last_message_at timestamptz;
  v_remaining_seconds integer;
begin
  if new.sender_id is null or new.sender_id is distinct from (select auth.uid()) then
    return new;
  end if;

  select c.kind, c.slow_mode_seconds, cm.role
    into v_kind, v_slow_mode_seconds, v_actor_role
  from public.conversations c
  left join public.conversation_members cm
    on cm.conversation_id = c.id
   and cm.user_id = new.sender_id
   and cm.left_at is null
  where c.id = new.conversation_id;

  if v_kind is distinct from 'group'
     or coalesce(v_slow_mode_seconds, 0) = 0
     or v_actor_role is null
     or v_actor_role in ('owner', 'admin') then
    return new;
  end if;

  -- Serialize simultaneous sends from the same member in this group.
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(new.conversation_id::text || ':' || new.sender_id::text, 0)
  );

  select m.created_at
    into v_last_message_at
  from public.messages m
  where m.conversation_id = new.conversation_id
    and m.sender_id = new.sender_id
  order by m.created_at desc
  limit 1;

  if v_last_message_at is not null then
    v_remaining_seconds := ceil(extract(epoch from (
      v_last_message_at
      + make_interval(secs => v_slow_mode_seconds)
      - clock_timestamp()
    )))::integer;

    if v_remaining_seconds > 0 then
      raise exception 'SLOW_MODE_ACTIVE:%', v_remaining_seconds
        using errcode = 'P0001';
    end if;
  end if;

  return new;
end;
$$;

revoke all on function private.enforce_group_slow_mode_before_insert() from public, anon, authenticated;

drop trigger if exists enforce_group_slow_mode_before_insert on public.messages;
create trigger enforce_group_slow_mode_before_insert
before insert on public.messages
for each row execute function private.enforce_group_slow_mode_before_insert();

create or replace function private.update_group_slow_mode_impl(
  p_conversation_id uuid,
  p_seconds integer
) returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := (select auth.uid());
begin
  if v_actor is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;

  if p_seconds not in (0, 5, 10, 15, 30, 60) then
    raise exception 'Unsupported slow mode interval' using errcode = '22023';
  end if;

  update public.conversations c
  set slow_mode_seconds = p_seconds,
      updated_at = now()
  where c.id = p_conversation_id
    and c.kind = 'group'
    and exists (
      select 1
      from public.conversation_members cm
      where cm.conversation_id = c.id
        and cm.user_id = v_actor
        and cm.left_at is null
        and cm.role = 'owner'
    );

  if not found then
    raise exception 'Only the group owner can change slow mode' using errcode = '42501';
  end if;
end;
$$;

create or replace function public.update_group_slow_mode(
  p_conversation_id uuid,
  p_seconds integer
) returns void
language sql
security invoker
set search_path = ''
as $$
  select private.update_group_slow_mode_impl(p_conversation_id, p_seconds);
$$;

revoke all on function private.update_group_slow_mode_impl(uuid, integer) from public, anon;
revoke all on function public.update_group_slow_mode(uuid, integer) from public, anon;
grant usage on schema private to authenticated;
grant execute on function private.update_group_slow_mode_impl(uuid, integer) to authenticated;
grant execute on function public.update_group_slow_mode(uuid, integer) to authenticated;
