-- Permanently remove channel messages when an authorized channel admin deletes them.
-- Unlike the general delete RPC, this leaves no tombstone visible in the channel.
create or replace function public.permanently_delete_channel_message(p_message_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_user uuid := (select auth.uid());
  v_conversation uuid;
  v_kind text;
  v_role text;
begin
  if v_user is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;

  select m.conversation_id, c.kind
    into v_conversation, v_kind
  from public.messages m
  join public.conversations c on c.id = m.conversation_id
  where m.id = p_message_id;

  if v_conversation is null or v_kind <> 'channel'
     or not private.is_active_conversation_member(v_conversation) then
    raise exception 'Channel message not found' using errcode = '42501';
  end if;

  select cm.role into v_role
  from public.conversation_members cm
  where cm.conversation_id = v_conversation
    and cm.user_id = v_user
    and cm.left_at is null;

  if coalesce(v_role, 'member') not in ('owner', 'admin') then
    raise exception 'Only channel admins can permanently delete messages' using errcode = '42501';
  end if;

  delete from public.messages where id = p_message_id;
end;
$function$;

revoke all on function public.permanently_delete_channel_message(uuid) from public, anon;
grant execute on function public.permanently_delete_channel_message(uuid) to authenticated;
