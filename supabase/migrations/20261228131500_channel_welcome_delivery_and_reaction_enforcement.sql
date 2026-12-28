-- Deliver configured channel welcome messages on genuine member joins and
-- enforce channel reaction settings in PostgreSQL, not only in the Flutter UI.

create or replace function private.deliver_channel_welcome_message()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_kind text;
  v_channel_owner uuid;
  v_welcome_message text;
  v_message_id uuid;
begin
  -- A creator is not a joining subscriber. Repeated updates to an active
  -- membership are also ignored; only a new membership or a genuine rejoin
  -- reaches the delivery path.
  if new.role = 'owner' then
    return new;
  end if;

  if tg_op = 'UPDATE' then
    if old.left_at is null or new.left_at is not null then
      return new;
    end if;
  elsif new.left_at is not null then
    return new;
  end if;

  select c.kind, c.created_by, ch.welcome_message
    into v_kind, v_channel_owner, v_welcome_message
  from public.conversations c
  join public.channels ch on ch.conversation_id = c.id
  where c.id = new.conversation_id;

  if not found or v_kind <> 'channel'
     or v_channel_owner is null
     or nullif(btrim(v_welcome_message), '') is null then
    return new;
  end if;

  insert into public.messages (
    conversation_id, sender_id, message_type, body
  ) values (
    new.conversation_id, v_channel_owner, 'system', btrim(v_welcome_message)
  )
  returning id into v_message_id;

  -- A welcome notice is informational, not a new unread message for every
  -- existing subscriber.
  update public.message_receipts
  set read_at = coalesce(read_at, now())
  where message_id = v_message_id;

  return new;
end;
$function$;

revoke all on function private.deliver_channel_welcome_message()
  from public, anon, authenticated;

drop trigger if exists deliver_channel_welcome_on_membership
  on public.conversation_members;

create trigger deliver_channel_welcome_on_membership
after insert or update of left_at on public.conversation_members
for each row
execute function private.deliver_channel_welcome_message();


create or replace function private.enforce_channel_reaction_settings()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_kind text;
  v_reactions_enabled boolean;
  v_allowed_reactions text[];
begin
  select c.kind, ch.reactions_enabled, ch.allowed_reactions
    into v_kind, v_reactions_enabled, v_allowed_reactions
  from public.messages m
  join public.conversations c on c.id = m.conversation_id
  left join public.channels ch on ch.conversation_id = c.id
  where m.id = new.message_id;

  if not found then
    raise exception 'Message not found' using errcode = 'P0002';
  end if;

  -- Group and direct-chat reactions keep their existing behavior.
  if v_kind <> 'channel' then
    return new;
  end if;

  if coalesce(v_reactions_enabled, false) is false then
    raise exception 'Reactions are disabled for this channel'
      using errcode = '42501';
  end if;

  if new.emoji is null
     or not (new.emoji = any(coalesce(v_allowed_reactions, array[]::text[]))) then
    raise exception 'This reaction is not allowed in the channel'
      using errcode = '22023';
  end if;

  return new;
end;
$function$;

revoke all on function private.enforce_channel_reaction_settings()
  from public, anon, authenticated;

drop trigger if exists enforce_channel_reaction_settings
  on public.message_reactions;

create trigger enforce_channel_reaction_settings
before insert or update of message_id, emoji on public.message_reactions
for each row
execute function private.enforce_channel_reaction_settings();


-- System welcome messages must not fan out push notifications to all
-- subscribers. Keep the existing notification behavior for ordinary messages.
create or replace function public.handle_message_notification()
returns trigger
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $function$
declare
  member record;
  v_enabled boolean;
begin
  if new.deleted_at is not null or new.message_type = 'system' then
    return new;
  end if;

  for member in
    select user_id, muted_until
    from public.conversation_members
    where conversation_id = new.conversation_id
      and user_id <> new.sender_id
      and left_at is null
  loop
    if member.muted_until is not null and member.muted_until > now() then
      continue;
    end if;
    select coalesce((select messages_enabled from public.user_notification_preferences
      where user_id = member.user_id), true) into v_enabled;
    if v_enabled then
      insert into public.notifications
        (recipient_id, actor_id, type, entity_id, entity_type, message)
      values
        (member.user_id, new.sender_id, 'message_new', new.conversation_id,
         'conversation', 'پیام جدیدی برای شما ارسال کرد.');
    end if;
  end loop;
  return new;
end;
$function$;
