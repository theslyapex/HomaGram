-- Count unique authenticated viewers for each channel message.
-- Viewer identities remain private; clients can only read aggregate counts via RPC.

create table private.channel_message_views (
  message_id uuid not null references public.messages(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  viewed_at timestamptz not null default now(),
  primary key (message_id, user_id)
);

create index channel_message_views_user_idx
  on private.channel_message_views(user_id, viewed_at desc);

alter table private.channel_message_views enable row level security;
revoke all on private.channel_message_views from public, anon, authenticated;

create or replace function private.record_channel_message_view(p_message_id uuid)
returns bigint
language plpgsql
security definer
set search_path = ''
as $function$
declare
  viewer_id uuid := auth.uid();
  target_conversation_id uuid;
  target_sender_id uuid;
  target_kind text;
begin
  if viewer_id is null then
    raise exception 'AUTH_REQUIRED';
  end if;

  select m.conversation_id, m.sender_id, c.kind
    into target_conversation_id, target_sender_id, target_kind
  from public.messages m
  join public.conversations c on c.id = m.conversation_id
  where m.id = p_message_id and m.deleted_at is null;

  if not found or target_kind <> 'channel' then
    return 0;
  end if;

  if not exists (
    select 1 from public.conversation_members cm
    where cm.conversation_id = target_conversation_id
      and cm.user_id = viewer_id
      and cm.left_at is null
  ) then
    raise exception 'CHANNEL_MEMBERSHIP_REQUIRED';
  end if;

  if target_sender_id <> viewer_id then
    insert into private.channel_message_views(message_id, user_id)
    values (p_message_id, viewer_id)
    on conflict (message_id, user_id) do nothing;
  end if;

  return (
    select count(*)::bigint
    from private.channel_message_views v
    where v.message_id = p_message_id
  );
end;
$function$;

create or replace function private.get_channel_message_view_counts(p_message_ids uuid[])
returns table(message_id uuid, view_count bigint)
language sql
stable
security definer
set search_path = ''
as $function$
  with requested as (
    select distinct unnest(coalesce(p_message_ids, '{}'::uuid[])) as id
    where cardinality(coalesce(p_message_ids, '{}'::uuid[])) <= 200
  )
  select m.id, count(v.user_id)::bigint
  from requested r
  join public.messages m on m.id = r.id
  join public.conversations c on c.id = m.conversation_id
  left join private.channel_message_views v on v.message_id = m.id
  where c.kind = 'channel'
    and m.deleted_at is null
    and exists (
      select 1 from public.conversation_members cm
      where cm.conversation_id = m.conversation_id
        and cm.user_id = (select auth.uid())
        and cm.left_at is null
    )
  group by m.id;
$function$;

revoke all on function private.record_channel_message_view(uuid) from public, anon, authenticated;
revoke all on function private.get_channel_message_view_counts(uuid[]) from public, anon, authenticated;
grant usage on schema private to authenticated;
grant execute on function private.record_channel_message_view(uuid) to authenticated;
grant execute on function private.get_channel_message_view_counts(uuid[]) to authenticated;

create or replace function public.record_channel_message_view(p_message_id uuid)
returns bigint
language sql
security invoker
set search_path = ''
as $function$
  select private.record_channel_message_view(p_message_id);
$function$;

create or replace function public.get_channel_message_view_counts(p_message_ids uuid[])
returns table(message_id uuid, view_count bigint)
language sql
stable
security invoker
set search_path = ''
as $function$
  select * from private.get_channel_message_view_counts(p_message_ids);
$function$;

revoke all on function public.record_channel_message_view(uuid) from public, anon;
revoke all on function public.get_channel_message_view_counts(uuid[]) from public, anon;
grant execute on function public.record_channel_message_view(uuid) to authenticated;
grant execute on function public.get_channel_message_view_counts(uuid[]) to authenticated;
