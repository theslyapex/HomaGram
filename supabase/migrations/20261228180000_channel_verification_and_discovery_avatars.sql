-- Channel verification requests and discovery avatar metadata.
alter table public.verification_requests
  add column if not exists subject_type text not null default 'profile',
  add column if not exists conversation_id uuid references public.conversations(id) on delete cascade;

alter table public.verification_requests
  add constraint verification_requests_subject_type_check
  check (subject_type in ('profile','channel'));

alter table public.verification_requests
  add constraint verification_requests_subject_target_check
  check (
    (subject_type='profile' and conversation_id is null)
    or (subject_type='channel' and conversation_id is not null)
  );

create unique index if not exists verification_requests_one_active_channel_idx
  on public.verification_requests(conversation_id)
  where subject_type='channel' and status in ('pending','under_review','needs_info');

create or replace function private.submit_channel_verification_request(
  p_conversation_id uuid,
  p_category text,
  p_legal_name text,
  p_phone text default null,
  p_public_links jsonb default '[]'::jsonb,
  p_explanation text default null,
  p_evidence_paths text[] default '{}'
) returns uuid
language plpgsql security definer set search_path='' as $$
declare v_request uuid; v_owner uuid;
begin
  if (select auth.uid()) is null then raise exception 'Authentication required' using errcode='28000'; end if;
  if jsonb_typeof(coalesce(p_public_links,'[]'::jsonb)) <> 'array' then
    raise exception 'Public links must be an array' using errcode='22023';
  end if;
  if char_length(trim(coalesce(p_category,''))) not between 2 and 80
    or char_length(trim(coalesce(p_legal_name,''))) not between 2 and 160
    or char_length(trim(coalesce(p_explanation,''))) not between 20 and 4000 then
    raise exception 'Invalid verification request fields' using errcode='22023';
  end if;
  select cm.user_id into v_owner
  from public.conversation_members cm
  join public.conversations c on c.id=cm.conversation_id and c.kind='channel'
  where cm.conversation_id=p_conversation_id
    and cm.user_id=(select auth.uid())
    and cm.role='owner'
    and cm.left_at is null
  limit 1;
  if v_owner is null then raise exception 'Only the channel owner can request verification' using errcode='42501'; end if;
  if exists(select 1 from public.channels where conversation_id=p_conversation_id and is_verified=true) then
    raise exception 'Channel is already verified' using errcode='23505';
  end if;
  insert into public.verification_requests(
    user_id,applicant_type,category,legal_name,phone,public_links,explanation,evidence_paths,
    subject_type,conversation_id
  ) values (
    v_owner,'organization',trim(p_category),trim(p_legal_name),nullif(trim(coalesce(p_phone,'')),''),
    coalesce(p_public_links,'[]'::jsonb),trim(p_explanation),coalesce(p_evidence_paths,'{}'),
    'channel',p_conversation_id
  ) returning id into v_request;
  return v_request;
end $$;
revoke all on function private.submit_channel_verification_request(uuid,text,text,text,jsonb,text,text[]) from public,anon;
grant execute on function private.submit_channel_verification_request(uuid,text,text,text,jsonb,text,text[]) to authenticated;

create or replace function public.submit_channel_verification_request(
  p_conversation_id uuid,
  p_category text,
  p_legal_name text,
  p_phone text default null,
  p_public_links jsonb default '[]'::jsonb,
  p_explanation text default null,
  p_evidence_paths text[] default '{}'
) returns uuid language sql security invoker set search_path='' as $$
  select private.submit_channel_verification_request(
    p_conversation_id,p_category,p_legal_name,p_phone,p_public_links,p_explanation,p_evidence_paths
  );
$$;
revoke all on function public.submit_channel_verification_request(uuid,text,text,text,jsonb,text,text[]) from public,anon;
grant execute on function public.submit_channel_verification_request(uuid,text,text,text,jsonb,text,text[]) to authenticated;

create or replace function private.admin_review_verification(p_request_id uuid,p_status text,p_note text default null)
returns void language plpgsql security definer set search_path='' as $$
declare v_user uuid; v_subject text; v_conversation uuid;
begin
 if not private.is_admin() then raise exception 'Administrator access required' using errcode='42501'; end if;
 if p_status not in ('under_review','needs_info','approved','rejected') then raise exception 'Invalid status' using errcode='22023'; end if;
 select user_id,subject_type,conversation_id into v_user,v_subject,v_conversation
 from public.verification_requests where id=p_request_id for update;
 if v_user is null then raise exception 'Request not found' using errcode='P0002'; end if;
 update public.verification_requests set status=p_status,reviewer_id=(select auth.uid()),
 review_note=nullif(left(trim(coalesce(p_note,'')),2000),''),reviewed_at=now(),updated_at=now()
 where id=p_request_id;
 if v_subject='channel' then
   if p_status='approved' then update public.channels set is_verified=true where conversation_id=v_conversation; end if;
   if p_status='rejected' then update public.channels set is_verified=false where conversation_id=v_conversation; end if;
 else
   if p_status='approved' then update public.profiles set is_verified=true,updated_at=now() where id=v_user; end if;
   if p_status='rejected' then update public.profiles set is_verified=false,updated_at=now() where id=v_user; end if;
 end if;
 insert into private.admin_audit_logs(actor_id,target_user_id,action,metadata)
 values((select auth.uid()),v_user,'verification_request_reviewed',
 jsonb_build_object('request_id',p_request_id,'status',p_status,'subject_type',v_subject,'conversation_id',v_conversation));
 insert into public.notifications(recipient_id,actor_id,type,entity_id,entity_type,message)
 values(v_user,(select auth.uid()),'verification_update',p_request_id,
 case when v_subject='channel' then 'conversation' else 'profile' end,
 case p_status when 'approved' then 'درخواست تأیید شما پذیرفته شد.'
 when 'needs_info' then 'برای درخواست تأیید شما، اطلاعات بیشتری لازم است.'
 when 'rejected' then 'درخواست تأیید شما پذیرفته نشد.'
 else 'درخواست تأیید شما در حال بررسی است.' end);
end $$;

drop function if exists public.search_public_communities(text,text,integer,integer);
drop function if exists private.search_public_communities_impl(text,text,integer,integer);

create function private.search_public_communities_impl(
 p_query text default '', p_kind text default 'all', p_limit integer default 30, p_offset integer default 0
) returns table(
 conversation_id uuid, kind text, title text, slug text, description text,
 member_count bigint, is_member boolean, is_verified boolean, created_at timestamptz, photo_path text
) language plpgsql stable security definer set search_path='' as $$
declare v_actor uuid := (select auth.uid()); v_query text := translate(lower(btrim(coalesce(p_query,''))),'%_','');
 v_kind text := lower(coalesce(p_kind,'all'));
begin
 if v_actor is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if char_length(v_query)>80 then raise exception 'Search query is too long' using errcode='22023'; end if;
 if v_kind not in ('all','group','channel') then raise exception 'Invalid community type' using errcode='22023'; end if;
 return query
 select c.id,c.kind,coalesce(c.title,''),case when c.kind='channel' then ch.slug else c.public_slug end,
 case when c.kind='channel' then ch.description else c.description end,
 count(cm.user_id)::bigint,coalesce(bool_or(cm.user_id=v_actor),false),
 case when c.kind='channel' then coalesce(ch.is_verified,false) else false end,
 c.created_at,c.photo_path
 from public.conversations c
 left join public.channels ch on ch.conversation_id=c.id
 left join public.conversation_members cm on cm.conversation_id=c.id and cm.left_at is null
 where ((c.kind='group' and c.is_public=true and c.public_slug is not null) or (c.kind='channel' and ch.is_public=true))
 and (v_kind='all' or c.kind=v_kind)
 and (v_query='' or c.title ilike '%'||v_query||'%' or
 (case when c.kind='channel' then ch.slug else c.public_slug end) ilike '%'||v_query||'%' or
 (case when c.kind='channel' then ch.description else c.description end) ilike '%'||v_query||'%')
 group by c.id,c.kind,c.title,c.created_at,ch.slug,ch.description,ch.is_verified,c.public_slug,c.description,c.photo_path
 order by count(cm.user_id) desc,c.created_at desc
 limit greatest(1,least(coalesce(p_limit,30),50)) offset greatest(coalesce(p_offset,0),0);
end $$;

create function public.search_public_communities(
 p_query text default '',p_kind text default 'all',p_limit integer default 30,p_offset integer default 0
) returns table(
 conversation_id uuid,kind text,title text,slug text,description text,member_count bigint,
 is_member boolean,is_verified boolean,created_at timestamptz,photo_path text
) language sql stable set search_path='' as $$
 select * from private.search_public_communities_impl(p_query,p_kind,p_limit,p_offset);
$$;
revoke all on function private.search_public_communities_impl(text,text,integer,integer) from public,anon;
grant execute on function private.search_public_communities_impl(text,text,integer,integer) to authenticated;
revoke all on function public.search_public_communities(text,text,integer,integer) from public,anon;
grant execute on function public.search_public_communities(text,text,integer,integer) to authenticated;
