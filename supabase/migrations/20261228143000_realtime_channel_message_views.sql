-- Realtime aggregate-only updates for channel message view counters.
-- The broadcast payload deliberately excludes viewer identity and all row metadata.

create or replace function private.broadcast_channel_message_view_count()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  target_conversation_id uuid;
  aggregate_view_count bigint;
begin
  select m.conversation_id
    into target_conversation_id
  from public.messages m
  join public.conversations c on c.id = m.conversation_id
  where m.id = new.message_id
    and c.kind = 'channel';

  if target_conversation_id is null then
    return new;
  end if;

  select count(*)::bigint
    into aggregate_view_count
  from private.channel_message_views v
  where v.message_id = new.message_id;

  perform realtime.send(
    jsonb_build_object(
      'message_id', new.message_id,
      'view_count', aggregate_view_count
    ),
    'channel_message_view_count',
    'channel:' || target_conversation_id::text || ':message-views',
    true
  );

  return new;
end;
$function$;

revoke all on function private.broadcast_channel_message_view_count()
  from public, anon, authenticated;

drop trigger if exists channel_message_views_broadcast_count
  on private.channel_message_views;

create trigger channel_message_views_broadcast_count
after insert on private.channel_message_views
for each row
execute function private.broadcast_channel_message_view_count();

drop policy if exists "Channel members can receive message view broadcasts"
  on realtime.messages;

create policy "Channel members can receive message view broadcasts"
on realtime.messages
for select
to authenticated
using (
  split_part((select realtime.topic()), ':', 1) = 'channel'
  and split_part((select realtime.topic()), ':', 3) = 'message-views'
  and exists (
    select 1
    from public.conversations c
    join public.conversation_members cm
      on cm.conversation_id = c.id
    where c.id::text = split_part((select realtime.topic()), ':', 2)
      and c.kind = 'channel'
      and cm.user_id = (select auth.uid())
      and cm.left_at is null
  )
);
