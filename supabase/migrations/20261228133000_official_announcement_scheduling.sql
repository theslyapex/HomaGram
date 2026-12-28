-- Server-side scheduler for official HomaGram announcements.
-- Every minute, due campaigns are atomically queued for all active official-channel members.
create extension if not exists pg_cron;

create or replace function public.publish_official_announcement_internal(p_announcement_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_announcement public.official_announcements%rowtype;
  v_channel_id uuid;
  v_queued integer := 0;
begin
  select * into v_announcement
  from public.official_announcements
  where id = p_announcement_id
  for update;

  if not found then raise exception 'announcement_not_found'; end if;
  if v_announcement.status = 'published' then
    return jsonb_build_object('status','already_published','recipients',v_announcement.recipient_count);
  end if;
  if v_announcement.status = 'cancelled' then raise exception 'announcement_cancelled'; end if;
  if v_announcement.status = 'scheduled' and v_announcement.scheduled_at > now() then
    raise exception 'announcement_not_due';
  end if;

  select c.conversation_id into v_channel_id
  from public.channels c
  where lower(c.slug) = 'homagram' and c.is_system_channel = true
  limit 1;
  if v_channel_id is null then raise exception 'official_channel_not_found'; end if;

  with recipients as (
    select cm.user_id
    from public.conversation_members cm
    where cm.conversation_id = v_channel_id and cm.left_at is null
  ), created_notifications as (
    insert into public.notifications(recipient_id, actor_id, type, entity_id, entity_type, message, priority)
    select r.user_id, null, 'official_announcement', v_announcement.id,
      'official_announcement', v_announcement.title || E'\\n' || v_announcement.body, v_announcement.priority
    from recipients r
    on conflict do nothing
    returning id, recipient_id
  ), logged as (
    insert into public.official_announcement_deliveries(announcement_id,recipient_id,notification_id)
    select v_announcement.id, n.recipient_id, n.id from created_notifications n
    on conflict (announcement_id,recipient_id) do nothing
    returning recipient_id
  )
  select count(*) into v_queued from logged;

  update public.official_announcements
  set status='published', published_at=coalesce(published_at,now()),
      recipient_count=(select count(*) from public.official_announcement_deliveries d where d.announcement_id=p_announcement_id),
      updated_at=now()
  where id=p_announcement_id;

  return jsonb_build_object('status','published','newly_queued',v_queued,
    'recipients',(select count(*) from public.official_announcement_deliveries d where d.announcement_id=p_announcement_id));
end;
$$;

revoke all on function public.publish_official_announcement_internal(uuid) from public, anon, authenticated;

create or replace function public.admin_publish_official_announcement(p_announcement_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null or not public.is_current_user_admin() then
    raise exception 'admin_required' using errcode = '42501';
  end if;
  return public.publish_official_announcement_internal(p_announcement_id);
end;
$$;
revoke all on function public.admin_publish_official_announcement(uuid) from public, anon;
grant execute on function public.admin_publish_official_announcement(uuid) to authenticated;

create or replace function public.dispatch_due_official_announcements()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_announcement_id uuid;
  v_processed integer := 0;
begin
  for v_announcement_id in
    select id
    from public.official_announcements
    where status = 'scheduled' and scheduled_at <= now()
    order by scheduled_at asc
    for update skip locked
    limit 100
  loop
    perform public.publish_official_announcement_internal(v_announcement_id);
    v_processed := v_processed + 1;
  end loop;

  return jsonb_build_object('processed', v_processed, 'checked_at', now());
end;
$$;
revoke all on function public.dispatch_due_official_announcements() from public, anon, authenticated;

do $$
begin
  if exists (select 1 from cron.job where jobname = 'homagram-official-announcement-dispatch') then
    perform cron.unschedule((select jobid from cron.job where jobname = 'homagram-official-announcement-dispatch' limit 1));
  end if;
  perform cron.schedule(
    'homagram-official-announcement-dispatch',
    '* * * * *',
    'select public.dispatch_due_official_announcements();'
  );
end;
$$;
