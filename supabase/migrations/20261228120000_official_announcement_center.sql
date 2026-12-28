-- Official HomaGram announcement center: campaigns, recipient ledger and safe admin publishing.
create table if not exists public.official_announcements (
  id uuid primary key default gen_random_uuid(),
  title text not null check (char_length(btrim(title)) between 3 and 120),
  body text not null check (char_length(btrim(body)) between 3 and 5000),
  priority text not null default 'normal' check (priority in ('normal','important','urgent')),
  image_url text,
  action_url text,
  status text not null default 'draft' check (status in ('draft','scheduled','published','cancelled')),
  scheduled_at timestamptz,
  created_by uuid not null references auth.users(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  published_at timestamptz,
  recipient_count integer not null default 0,
  constraint official_announcement_schedule_check check (
    (status <> 'scheduled') or scheduled_at is not null
  )
);
create index if not exists official_announcements_status_schedule_idx
  on public.official_announcements(status, scheduled_at);
create table if not exists public.official_announcement_deliveries (
  id uuid primary key default gen_random_uuid(),
  announcement_id uuid not null references public.official_announcements(id) on delete cascade,
  recipient_id uuid not null references auth.users(id) on delete cascade,
  notification_id uuid references public.notifications(id) on delete set null,
  queued_at timestamptz not null default now(),
  unique (announcement_id, recipient_id)
);
create index if not exists official_announcement_deliveries_recipient_idx
  on public.official_announcement_deliveries(recipient_id, queued_at desc);
alter table public.official_announcements enable row level security;
alter table public.official_announcement_deliveries enable row level security;
drop policy if exists "Admins manage official announcements" on public.official_announcements;
create policy "Admins manage official announcements"
  on public.official_announcements for all to authenticated
  using ((select public.is_current_user_admin()))
  with check ((select public.is_current_user_admin()));
drop policy if exists "Recipients read delivered official announcements" on public.official_announcements;
create policy "Recipients read delivered official announcements"
  on public.official_announcements for select to authenticated
  using (exists (
    select 1 from public.official_announcement_deliveries d
    where d.announcement_id = official_announcements.id
      and d.recipient_id = (select auth.uid())
  ));
drop policy if exists "Admins read official announcement deliveries" on public.official_announcement_deliveries;
create policy "Admins and recipients read official announcement deliveries"
  on public.official_announcement_deliveries for select to authenticated
  using ((select public.is_current_user_admin()) or recipient_id = (select auth.uid()));
grant select, insert, update, delete on public.official_announcements to authenticated;
grant select on public.official_announcement_deliveries to authenticated;
alter table public.notifications add column if not exists priority text not null default 'normal' check (priority in ('normal','important','urgent'));
alter table public.notifications drop constraint if exists notifications_type_check;
alter table public.notifications add constraint notifications_type_check check (type = any (array[
  'follow','post_like','post_comment','comment_reply','post_repost','story_reaction',
  'message_new','support_message','support_reply','verification_update',
  'moderation_notice','report_reviewed','story_mention','post_mention',
  'official_announcement'
]::text[]));
alter table public.notifications drop constraint if exists notifications_entity_type_check;
alter table public.notifications add constraint notifications_entity_type_check check (
  entity_type = any (array['profile','post','comment','story','conversation','official_announcement']::text[])
);
create or replace function public.admin_publish_official_announcement(p_announcement_id uuid)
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
  if auth.uid() is null or not public.is_current_user_admin() then
    raise exception 'admin_required' using errcode = '42501';
  end if;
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
  from public.channels c where lower(c.slug) = 'homagram' and c.is_system_channel = true
  limit 1;
  if v_channel_id is null then raise exception 'official_channel_not_found'; end if;

  with recipients as (
    select cm.user_id
    from public.conversation_members cm
    where cm.conversation_id = v_channel_id and cm.left_at is null
  ), created_notifications as (
    insert into public.notifications(recipient_id, actor_id, type, entity_id, entity_type, message, priority)
    select r.user_id, null, 'official_announcement', v_announcement.id,
      'official_announcement', v_announcement.title || E'\n' || v_announcement.body, v_announcement.priority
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
revoke all on function public.admin_publish_official_announcement(uuid) from public, anon;
grant execute on function public.admin_publish_official_announcement(uuid) to authenticated;

create or replace function public.admin_official_announcement_metrics(p_announcement_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_result jsonb;
begin
  if auth.uid() is null or not public.is_current_user_admin() then
    raise exception 'admin_required' using errcode = '42501';
  end if;
  select jsonb_build_object(
    'recipients', count(*),
    'read', count(*) filter (where n.is_read = true),
    'unread', count(*) filter (where n.id is not null and n.is_read = false),
    'queued', count(*) filter (where d.notification_id is not null)
  ) into v_result
  from public.official_announcement_deliveries d
  left join public.notifications n on n.id = d.notification_id
  where d.announcement_id = p_announcement_id;
  return coalesce(v_result, jsonb_build_object('recipients',0,'read',0,'unread',0,'queued',0));
end;
$$;
revoke all on function public.admin_official_announcement_metrics(uuid) from public, anon;
grant execute on function public.admin_official_announcement_metrics(uuid) to authenticated;
