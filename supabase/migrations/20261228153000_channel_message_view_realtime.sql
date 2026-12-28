-- Broadcast aggregate channel-message view counts to active members in real time.
-- The event deliberately contains no viewer identity or per-viewer data.

create policy "active channel members can receive message view broadcasts"
on realtime.messages
for select
to authenticated
using (
  extension = 'broadcast'
  and exists (
    select 1
    from public.conversations conv
    join public.conversation_members cm
      on cm.conversation_id = conv.id
    where conv.kind = 'channel'
      and (select realtime.topic()) =
        'channel:' || conv.id::text || ':message-views'
      and cm.user_id = (select auth.uid())
      and cm.left_at is null
  )
);

create or replace function private.broadcast_channel_message_view_count()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  target_conversation_id uuid;
  current_view_count bigint;
begin
  select m.conversation_id
    into target_conversation_id
  from public.messages m
  join public.conversations conv on conv.id = m.conversation_id
  where m.id = new.message_id
    and m.deleted_at is null
    and conv.kind = 'channel';

  if target_conversation_id is null then
    return null;
  end if;

  select count(*)::bigint
    into current_view_count
  from private.channel_message_views v
  where v.message_id = new.message_id;

  perform realtime.send(
    jsonb_build_object(
      'message_id', new.message_id,
      'view_count', current_view_count
    ),
    'channel_message_view_count_updated',
    'channel:' || target_conversation_id::text || ':message-views',
    true
  );

  return null;
end;
$function$;

revoke all on function private.broadcast_channel_message_view_count()
  from public, anon, authenticated;

create trigger channel_message_view_count_broadcast
  after insert on private.channel_message_views
  for each row
  execute function private.broadcast_channel_message_view_count();
