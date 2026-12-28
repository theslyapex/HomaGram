-- DRAFT ONLY: do not apply to production until reviewed and explicitly approved.
-- Access is limited to the case creator and its independent approver.
-- Conversation/member/message statistics are pre-aggregated to avoid join fan-out.
-- Conversation deletion is restricted while a case exists so its audit trail is retained.
-- Admin access to private conversation content is case-bound, time-limited, and audited.
-- Conversation index exposes metadata only; message bodies require a second-admin-approved case.

create table if not exists private.moderation_cases (
  id uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references public.conversations(id) on delete restrict,
  message_report_id uuid not null references public.message_reports(id) on delete restrict,
  category text not null check (category in (
    'credible_threat', 'harassment', 'fraud', 'exploitation',
    'nonconsensual_media', 'spam', 'other'
  )),
  reason text not null check (char_length(btrim(reason)) between 30 and 2000),
  status text not null default 'open'
    check (status in ('open', 'approved', 'denied', 'closed')),
  created_by uuid not null references auth.users(id),
  approved_by uuid references auth.users(id),
  approved_at timestamptz,
  access_expires_at timestamptz,
  closed_by uuid references auth.users(id),
  closed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint moderation_case_distinct_approver
    check (approved_by is null or approved_by <> created_by),
  constraint moderation_case_approval_fields
    check (
      (status <> 'approved' or (approved_by is not null and approved_at is not null
        and access_expires_at is not null))
    )
);

create index if not exists conversations_admin_moderation_activity_idx
  on public.conversations (updated_at desc, id);

create index if not exists moderation_cases_conversation_created_idx
  on private.moderation_cases (conversation_id, created_at desc);
create index if not exists moderation_cases_status_created_idx
  on private.moderation_cases (status, created_at desc);
create unique index if not exists moderation_cases_report_unique_idx
  on private.moderation_cases (message_report_id);

create table if not exists private.moderation_case_access_logs (
  id uuid primary key default gen_random_uuid(),
  case_id uuid not null references private.moderation_cases(id) on delete restrict,
  actor_id uuid not null references auth.users(id),
  action text not null check (action in (
    'case_opened', 'case_approved', 'case_denied',
    'messages_viewed', 'case_closed'
  )),
  reason text not null,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists moderation_case_access_logs_case_created_idx
  on private.moderation_case_access_logs (case_id, created_at desc);

alter table private.moderation_cases enable row level security;
alter table private.moderation_case_access_logs enable row level security;
revoke all on private.moderation_cases from public, anon, authenticated;
revoke all on private.moderation_case_access_logs from public, anon, authenticated;

create or replace function private.admin_list_conversation_index(
  p_limit integer default 50,
  p_offset integer default 0
)
returns table (
  conversation_id uuid,
  kind text,
  title text,
  created_at timestamptz,
  last_activity_at timestamptz,
  member_count bigint,
  message_count bigint,
  participant_labels text[]
)
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not private.is_admin() then
    raise exception 'admin access required' using errcode = '42501';
  end if;

  -- Select the page first, then aggregate only its conversations. This avoids
  -- scanning and grouping the entire messages table for every index request.
  return query
  with page as materialized (
    select c.id, c.kind, c.title, c.created_at, c.updated_at
    from public.conversations c
    order by c.updated_at desc, c.id
    limit least(greatest(coalesce(p_limit, 50), 1), 100)
    offset greatest(coalesce(p_offset, 0), 0)
  ), member_stats as (
    select cm.conversation_id,
           count(*)::bigint as member_count,
           (
             select coalesce(array_agg(label order by sort_key), array[]::text[])
             from (
               select case when p.username is not null then '@' || p.username
                           else coalesce(p.display_name, 'کاربر') end as label,
                      coalesce(p.username, p.display_name, '') as sort_key
               from public.conversation_members cm2
               left join public.profiles p on p.id = cm2.user_id
               where cm2.conversation_id = cm.conversation_id
                 and cm2.left_at is null
               order by coalesce(p.username, p.display_name, '')
               limit 5
             ) preview_members
           ) as participant_labels
    from public.conversation_members cm
    join page pg on pg.id = cm.conversation_id
    where cm.left_at is null
    group by cm.conversation_id
  ), message_stats as (
    select m.conversation_id, count(*)::bigint as message_count,
           max(m.created_at) as last_message_at
    from public.messages m
    join page pg on pg.id = m.conversation_id
    group by m.conversation_id
  )
  select pg.id, pg.kind, pg.title, pg.created_at,
         coalesce(ms.last_message_at, pg.updated_at) as last_activity_at,
         coalesce(members.member_count, 0)::bigint,
         coalesce(ms.message_count, 0)::bigint,
         coalesce(members.participant_labels, array[]::text[])
  from page pg
  left join member_stats members on members.conversation_id = pg.id
  left join message_stats ms on ms.conversation_id = pg.id
  order by pg.updated_at desc, pg.id;
end;
$$;

create or replace function private.admin_open_moderation_case(
  p_report_id uuid,
  p_category text,
  p_reason text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := auth.uid();
  v_conversation_id uuid;
  v_case_id uuid;
begin
  if v_actor is null or not private.is_admin() then
    raise exception 'admin access required' using errcode = '42501';
  end if;
  if char_length(btrim(coalesce(p_reason, ''))) < 30 then
    raise exception 'a detailed case reason is required';
  end if;

  -- Bind the report to the exact message and conversation. The live schema
  -- has separate FKs for message_id and conversation_id, not a composite FK.
  select r.conversation_id into v_conversation_id
  from public.message_reports r
  join public.messages m
    on m.id = r.message_id
   and m.conversation_id = r.conversation_id
  where r.id = p_report_id;

  if v_conversation_id is null then
    raise exception 'valid message report required';
  end if;

  insert into private.moderation_cases (
    conversation_id, message_report_id, category, reason, created_by
  ) values (
    v_conversation_id, p_report_id, p_category, btrim(p_reason), v_actor
  ) returning id into v_case_id;

  insert into private.moderation_case_access_logs(case_id, actor_id, action, reason)
  values (v_case_id, v_actor, 'case_opened', btrim(p_reason));
  return v_case_id;
end;
$$;

create or replace function private.admin_decide_moderation_case(
  p_case_id uuid,
  p_approve boolean,
  p_reason text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := auth.uid();
  v_case private.moderation_cases%rowtype;
begin
  if v_actor is null or not private.is_admin() then
    raise exception 'admin access required' using errcode = '42501';
  end if;
  if p_approve is null then
    raise exception 'approval decision is required' using errcode = '22023';
  end if;
  if char_length(btrim(coalesce(p_reason, ''))) < 20 then
    raise exception 'decision reason is required' using errcode = '22023';
  end if;

  select * into v_case
  from private.moderation_cases
  where id = p_case_id and status = 'open'
  for update;

  if not found then raise exception 'open case not found'; end if;
  if v_case.created_by = v_actor then
    raise exception 'case creator cannot approve their own case';
  end if;

  if p_approve then
    update private.moderation_cases
    set status = 'approved', approved_by = v_actor, approved_at = now(),
        access_expires_at = now() + interval '24 hours',
        updated_at = now()
    where id = p_case_id;
    insert into private.moderation_case_access_logs(case_id, actor_id, action, reason)
    values (p_case_id, v_actor, 'case_approved', btrim(p_reason));
  else
    update private.moderation_cases
    set status = 'denied', updated_at = now()
    where id = p_case_id;
    insert into private.moderation_case_access_logs(case_id, actor_id, action, reason)
    values (p_case_id, v_actor, 'case_denied', btrim(p_reason));
  end if;
end;
$$;

create or replace function private.admin_read_case_messages(
  p_case_id uuid,
  p_limit integer default 100,
  p_offset integer default 0
)
returns table (
  message_id uuid,
  sender_id uuid,
  username text,
  display_name text,
  message_type text,
  body text,
  created_at timestamptz,
  deleted_at timestamptz
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := auth.uid();
  v_case private.moderation_cases%rowtype;
  v_reason text;
begin
  if v_actor is null or not private.is_admin() then
    raise exception 'admin access required' using errcode = '42501';
  end if;

  select * into v_case
  from private.moderation_cases
  where id = p_case_id
  for share;

  if not found or v_case.status <> 'approved'
     or v_case.access_expires_at is null
     or v_case.access_expires_at <= now() then
    raise exception 'active approved case required' using errcode = '42501';
  end if;
  if v_actor not in (v_case.created_by, v_case.approved_by) then
    raise exception 'not assigned to this moderation case' using errcode = '42501';
  end if;

  v_reason := 'Approved case-bound review; case=' || p_case_id::text;
  insert into private.moderation_case_access_logs(case_id, actor_id, action, reason, metadata)
  values (p_case_id, v_actor, 'messages_viewed', v_reason,
          jsonb_build_object('limit', least(greatest(coalesce(p_limit,100),1),100),
                             'offset', greatest(coalesce(p_offset,0),0)));

  return query
  select m.id, m.sender_id, p.username, p.display_name,
         m.message_type, m.body, m.created_at, m.deleted_at
  from public.messages m
  left join public.profiles p on p.id = m.sender_id
  where m.conversation_id = v_case.conversation_id
  order by m.created_at asc, m.id asc
  limit least(greatest(coalesce(p_limit, 100), 1), 100)
  offset greatest(coalesce(p_offset, 0), 0);
end;
$$;

create or replace function private.admin_close_moderation_case(
  p_case_id uuid,
  p_reason text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare v_actor uuid := auth.uid();
begin
  if v_actor is null or not private.is_admin() then
    raise exception 'admin access required' using errcode = '42501';
  end if;
  if char_length(btrim(coalesce(p_reason, ''))) < 15 then
    raise exception 'closure reason is required' using errcode = '22023';
  end if;
  update private.moderation_cases
  set status = 'closed', closed_by = v_actor, closed_at = now(),
      access_expires_at = now(), updated_at = now()
  where id = p_case_id
    and status in ('open', 'approved')
    and (created_by = v_actor or approved_by = v_actor);
  if not found then
    raise exception 'active case not found or caller is not assigned' using errcode = '42501';
  end if;
  insert into private.moderation_case_access_logs(case_id, actor_id, action, reason)
  values (p_case_id, v_actor, 'case_closed', btrim(p_reason));
end;
$$;

grant usage on schema private to authenticated;
revoke all on function private.admin_list_conversation_index(integer, integer) from public, anon;
revoke all on function private.admin_open_moderation_case(uuid, text, text) from public, anon;
revoke all on function private.admin_decide_moderation_case(uuid, boolean, text) from public, anon;
revoke all on function private.admin_read_case_messages(uuid, integer, integer) from public, anon;
revoke all on function private.admin_close_moderation_case(uuid, text) from public, anon;
grant execute on function private.admin_list_conversation_index(integer, integer) to authenticated;
grant execute on function private.admin_open_moderation_case(uuid, text, text) to authenticated;
grant execute on function private.admin_decide_moderation_case(uuid, boolean, text) to authenticated;
grant execute on function private.admin_read_case_messages(uuid, integer, integer) to authenticated;
grant execute on function private.admin_close_moderation_case(uuid, text) to authenticated;

create or replace function public.admin_list_conversation_index(
  p_limit integer default 50, p_offset integer default 0
) returns table (
  conversation_id uuid, kind text, title text, created_at timestamptz,
  last_activity_at timestamptz, member_count bigint, message_count bigint,
  participant_labels text[]
)
language sql security invoker set search_path = ''
as $$ select * from private.admin_list_conversation_index(p_limit, p_offset); $$;

create or replace function public.admin_open_moderation_case(
  p_report_id uuid, p_category text, p_reason text
) returns uuid
language sql security invoker set search_path = ''
as $$ select private.admin_open_moderation_case(p_report_id, p_category, p_reason); $$;

create or replace function public.admin_decide_moderation_case(
  p_case_id uuid, p_approve boolean, p_reason text
) returns void
language sql security invoker set search_path = ''
as $$ select private.admin_decide_moderation_case(p_case_id, p_approve, p_reason); $$;

create or replace function public.admin_read_case_messages(
  p_case_id uuid, p_limit integer default 100, p_offset integer default 0
) returns table (
  message_id uuid, sender_id uuid, username text, display_name text,
  message_type text, body text, created_at timestamptz, deleted_at timestamptz
)
language sql security invoker set search_path = ''
as $$ select * from private.admin_read_case_messages(p_case_id, p_limit, p_offset); $$;

create or replace function public.admin_close_moderation_case(
  p_case_id uuid, p_reason text
) returns void
language sql security invoker set search_path = ''
as $$ select private.admin_close_moderation_case(p_case_id, p_reason); $$;

revoke all on function public.admin_list_conversation_index(integer, integer) from public, anon;
revoke all on function public.admin_open_moderation_case(uuid, text, text) from public, anon;
revoke all on function public.admin_decide_moderation_case(uuid, boolean, text) from public, anon;
revoke all on function public.admin_read_case_messages(uuid, integer, integer) from public, anon;
revoke all on function public.admin_close_moderation_case(uuid, text) from public, anon;
grant execute on function public.admin_list_conversation_index(integer, integer) to authenticated;
grant execute on function public.admin_open_moderation_case(uuid, text, text) to authenticated;
grant execute on function public.admin_decide_moderation_case(uuid, boolean, text) to authenticated;
grant execute on function public.admin_read_case_messages(uuid, integer, integer) to authenticated;
grant execute on function public.admin_close_moderation_case(uuid, text) to authenticated;

create or replace function private.admin_list_moderation_cases(
  p_status text default null,
  p_limit integer default 50,
  p_offset integer default 0
)
returns table (
  case_id uuid, conversation_id uuid, message_report_id uuid, category text,
  reason text, status text, created_by uuid, creator_username text,
  creator_display_name text, approved_by uuid, approver_username text,
  approver_display_name text, created_at timestamptz, approved_at timestamptz,
  access_expires_at timestamptz, closed_at timestamptz, access_log_count bigint
)
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not private.is_admin() then
    raise exception 'admin access required' using errcode = '42501';
  end if;
  if p_status is not null and p_status not in ('open', 'approved', 'denied', 'closed') then
    raise exception 'invalid case status' using errcode = '22023';
  end if;
  return query
  select c.id, c.conversation_id, c.message_report_id, c.category, c.reason,
         c.status, c.created_by, creator.username, creator.display_name,
         c.approved_by, approver.username, approver.display_name,
         c.created_at, c.approved_at, c.access_expires_at, c.closed_at,
         (select count(*) from private.moderation_case_access_logs l where l.case_id = c.id)
  from private.moderation_cases c
  left join public.profiles creator on creator.id = c.created_by
  left join public.profiles approver on approver.id = c.approved_by
  where p_status is null or c.status = p_status
  order by c.created_at desc
  limit least(greatest(coalesce(p_limit, 50), 1), 100)
  offset greatest(coalesce(p_offset, 0), 0);
end;
$$;
revoke all on function private.admin_list_moderation_cases(text, integer, integer) from public, anon;
grant execute on function private.admin_list_moderation_cases(text, integer, integer) to authenticated;

create or replace function public.admin_list_moderation_cases(
  p_status text default null, p_limit integer default 50, p_offset integer default 0
)
returns table (
  case_id uuid, conversation_id uuid, message_report_id uuid, category text,
  reason text, status text, created_by uuid, creator_username text,
  creator_display_name text, approved_by uuid, approver_username text,
  approver_display_name text, created_at timestamptz, approved_at timestamptz,
  access_expires_at timestamptz, closed_at timestamptz, access_log_count bigint
)
language sql security invoker set search_path = ''
as $$ select * from private.admin_list_moderation_cases(p_status, p_limit, p_offset); $$;
revoke all on function public.admin_list_moderation_cases(text, integer, integer) from public, anon;
grant execute on function public.admin_list_moderation_cases(text, integer, integer) to authenticated;
