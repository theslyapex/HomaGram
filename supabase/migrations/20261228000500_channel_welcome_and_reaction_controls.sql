-- Channel welcome message and reaction controls.
alter table public.channels
  add column if not exists welcome_message text not null default ''
    check (char_length(welcome_message) <= 500),
  add column if not exists reactions_enabled boolean not null default true,
  add column if not exists allowed_reactions text[] not null
    default array['❤️','👍','😂','😮','😢','🔥']::text[]
    check (cardinality(allowed_reactions) between 1 and 12);

create or replace function public.get_channel_engagement_settings(p_conversation_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare v_result jsonb;
begin
  if not exists (
    select 1 from public.conversation_members cm
    join public.conversations c on c.id = cm.conversation_id
    where cm.conversation_id = p_conversation_id
      and cm.user_id = (select auth.uid())
      and cm.left_at is null and cm.role in ('owner','admin')
      and c.kind = 'channel'
  ) then
    raise exception 'Only channel managers can view these settings' using errcode='42501';
  end if;
  select jsonb_build_object(
    'welcome_message', welcome_message,
    'reactions_enabled', reactions_enabled,
    'allowed_reactions', allowed_reactions
  ) into v_result
  from public.channels where conversation_id = p_conversation_id;
  if v_result is null then raise exception 'Channel not found' using errcode='P0002'; end if;
  return v_result;
end;
$function$;

create or replace function public.update_channel_engagement_settings(
  p_conversation_id uuid,
  p_welcome_message text,
  p_reactions_enabled boolean,
  p_allowed_reactions text[]
) returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare v_actor uuid := (select auth.uid());
begin
  if v_actor is null then raise exception 'Authentication required' using errcode='28000'; end if;
  if p_welcome_message is null or char_length(p_welcome_message) > 500 then
    raise exception 'Welcome message must be 500 characters or fewer' using errcode='22023';
  end if;
  if p_reactions_enabled is null or p_allowed_reactions is null
     or cardinality(p_allowed_reactions) not between 1 and 12
     or exists (select 1 from unnest(p_allowed_reactions) e where e is null or char_length(btrim(e)) = 0 or char_length(e) > 16)
     or cardinality(p_allowed_reactions) <> (select count(distinct e) from unnest(p_allowed_reactions) e) then
    raise exception 'Choose between 1 and 12 unique reactions' using errcode='22023';
  end if;
  update public.channels ch
  set welcome_message = btrim(p_welcome_message),
      reactions_enabled = p_reactions_enabled,
      allowed_reactions = p_allowed_reactions
  where ch.conversation_id = p_conversation_id
    and exists (
      select 1 from public.conversation_members cm
      where cm.conversation_id = ch.conversation_id
        and cm.user_id = v_actor and cm.left_at is null
        and cm.role in ('owner','admin')
    );
  if not found then raise exception 'Not permitted or channel not found' using errcode='42501'; end if;
end;
$function$;

revoke all on function public.get_channel_engagement_settings(uuid) from public, anon;
revoke all on function public.update_channel_engagement_settings(uuid,text,boolean,text[]) from public, anon;
grant execute on function public.get_channel_engagement_settings(uuid) to authenticated;
grant execute on function public.update_channel_engagement_settings(uuid,text,boolean,text[]) to authenticated;
