\set ON_ERROR_STOP on

-- Minimal Supabase-shaped fixture for isolated SQL behavior tests.
create role anon nologin;
create role authenticated nologin;

create schema auth;
create schema private;
create table auth.users (id uuid primary key);
create or replace function auth.uid()
returns uuid language sql stable
as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid; $$;
grant usage on schema auth to anon, authenticated;
grant execute on function auth.uid() to anon, authenticated;

create table private.admin_users (user_id uuid primary key);
create or replace function private.is_admin()
returns boolean language sql stable security definer set search_path = ''
as $$ select exists (select 1 from private.admin_users a where a.user_id = auth.uid()); $$;

create table public.profiles (
  id uuid primary key references auth.users(id),
  username text,
  display_name text
);
create table public.conversations (
  id uuid primary key,
  kind text not null,
  title text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create table public.conversation_members (
  conversation_id uuid not null references public.conversations(id),
  user_id uuid not null references auth.users(id),
  left_at timestamptz
);
create table public.messages (
  id uuid primary key,
  conversation_id uuid not null references public.conversations(id),
  sender_id uuid not null references auth.users(id),
  message_type text not null,
  body text,
  created_at timestamptz not null default now(),
  deleted_at timestamptz
);
create table public.message_reports (
  id uuid primary key,
  conversation_id uuid not null references public.conversations(id),
  reporter_id uuid not null references auth.users(id),
  sender_id uuid not null references auth.users(id),
  status text not null default 'open'
);

insert into auth.users(id) values
 ('00000000-0000-0000-0000-000000000001'),
 ('00000000-0000-0000-0000-000000000002'),
 ('00000000-0000-0000-0000-000000000003'),
 ('00000000-0000-0000-0000-000000000004');

insert into private.admin_users(user_id) values
 ('00000000-0000-0000-0000-000000000001'),
 ('00000000-0000-0000-0000-000000000002'),
 ('00000000-0000-0000-0000-000000000003');

insert into public.profiles(id, username, display_name) values
 ('00000000-0000-0000-0000-000000000001','admin_one','Admin One'),
 ('00000000-0000-0000-0000-000000000002','admin_two','Admin Two'),
 ('00000000-0000-0000-0000-000000000003','admin_three','Admin Three'),
 ('00000000-0000-0000-0000-000000000004','member_four','Member Four');

insert into public.conversations(id, kind, title) values
 ('10000000-0000-0000-0000-000000000001','direct',null),
 ('10000000-0000-0000-0000-000000000002','group','Fixture Group');

insert into public.conversation_members(conversation_id,user_id) values
 ('10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000001'),
 ('10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000004'),
 ('10000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000002');

insert into public.messages(id,conversation_id,sender_id,message_type,body) values
 ('20000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000001','text','fixture message one'),
 ('20000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000004','text','fixture message two'),
 ('20000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000002','text','unrelated fixture message');

insert into public.message_reports(id,conversation_id,reporter_id,sender_id) values
 ('30000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000004','00000000-0000-0000-0000-000000000001'),
 ('30000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000004');

\ir ../admin_moderation_cases.sql

create temporary table moderation_test_cases (label text primary key, case_id uuid);
grant all on moderation_test_cases to authenticated;

-- The wrappers must not be executable by anon, and tables must not be directly readable.
do $$
begin
  if has_function_privilege('anon', 'public.admin_list_conversation_index(integer,integer)', 'EXECUTE') then
    raise exception 'anon unexpectedly has conversation-index execution';
  end if;
  if has_function_privilege('anon', 'public.admin_read_case_messages(uuid,integer,integer)', 'EXECUTE') then
    raise exception 'anon unexpectedly has message-reader execution';
  end if;
  if has_table_privilege('authenticated', 'private.moderation_cases', 'SELECT') then
    raise exception 'authenticated unexpectedly has direct case-table SELECT';
  end if;
  if has_table_privilege('authenticated', 'private.moderation_case_access_logs', 'SELECT') then
    raise exception 'authenticated unexpectedly has direct access-log SELECT';
  end if;
end $$;

-- Non-admin must be rejected by the admin RPC.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000004',false);
do $$
begin
  begin
    perform * from public.admin_list_conversation_index(10,0);
    raise exception using errcode = 'ZX001', message = 'non-admin unexpectedly accessed index';
  exception when sqlstate '42501' then null;
  end;
end $$;
reset role;

-- Admin one opens a case. A report is mandatory and the reason must be substantive.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false);
insert into moderation_test_cases(label,case_id)
select 'close-flow', public.admin_open_moderation_case(
  '30000000-0000-0000-0000-000000000001',
  'harassment',
  'A documented moderation reason that is long enough for the case record.'
);
do $$
begin
  begin
    perform public.admin_open_moderation_case(
      '39999999-0000-0000-0000-000000000999',
      'harassment',
      'A documented moderation reason that is long enough for the case record.'
    );
    raise exception using errcode = 'ZX001', message = 'case opened without a report';
  exception when sqlstate 'P0001' then null;
  end;
end $$;
-- Creator cannot approve their own case.
do $$
declare v_case uuid;
begin
  select case_id into v_case from moderation_test_cases where label='close-flow';
  begin
    perform public.admin_decide_moderation_case(
      v_case, true, 'Independent approval decision reason for test.'
    );
    raise exception using errcode = 'ZX001', message = 'creator self-approved case';
  exception when sqlstate 'P0001' then null;
  end;
end $$;
reset role;

-- A different admin approves; a third admin is not assigned and cannot read.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
do $$
declare v_case uuid;
begin
  select case_id into v_case from moderation_test_cases where label='close-flow';
  begin
    perform public.admin_decide_moderation_case(
      v_case, null, 'Independent second-admin approval for this test case.'
    );
    raise exception using errcode = 'ZX001', message = 'null decision was accepted';
  exception when sqlstate '22023' then null;
  end;
  perform public.admin_decide_moderation_case(
    v_case, true, 'Independent second-admin approval for this test case.'
  );
end $$;
reset role;

set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000003',false);
do $$
declare v_case uuid;
begin
  select case_id into v_case from moderation_test_cases where label='close-flow';
  begin
    perform * from public.admin_read_case_messages(v_case,100,0);
    raise exception using errcode = 'ZX001', message = 'unassigned admin read case messages';
  exception when sqlstate '42501' then null;
  end;
end $$;
reset role;

-- Assigned approver can read; the read is audited; queue returns metadata only.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
do $test$
declare v_case uuid; v_count integer; v_logs bigint;
begin
  select case_id into v_case from moderation_test_cases where label='close-flow';
  select count(*) into v_count from public.admin_read_case_messages(v_case,100,0);
  if v_count <> 2 then raise exception 'expected 2 messages, received %', v_count; end if;
end $test$;
-- Separate statement/snapshot verifies the access log written by the preceding read.
do $test$
declare v_case uuid; v_logs bigint;
begin
  select case_id into v_case from moderation_test_cases where label='close-flow';
  select access_log_count into v_logs
  from public.admin_list_moderation_cases('approved',50,0)
  where case_id = v_case;
  if v_logs <> 3 then raise exception 'expected 3 access logs before close, received %', v_logs; end if;
end $test$;
reset role;

-- An admin who is not assigned to the case cannot close it.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000003',false);
do $test$
declare v_case uuid;
begin
  select case_id into v_case from moderation_test_cases where label='close-flow';
  begin
    perform public.admin_close_moderation_case(
      v_case, 'Unauthorized closure attempt for the test case.'
    );
    raise exception using errcode = 'ZX001', message = 'unassigned admin closed case';
  exception when sqlstate '42501' then null;
  end;
end $test$;
reset role;

-- Assigned creator can close; message access is revoked immediately.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false);
do $$
declare v_case uuid;
begin
  select case_id into v_case from moderation_test_cases where label='close-flow';
  perform public.admin_close_moderation_case(
    v_case, 'Closing this moderation case after review is complete.'
  );
  begin
    perform * from public.admin_read_case_messages(v_case,100,0);
    raise exception using errcode = 'ZX001', message = 'closed case remained readable';
  exception when sqlstate '42501' then null;
  end;
end $$;
reset role;

-- Second case: verify expiry enforcement independently of close.
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false);
insert into moderation_test_cases(label,case_id)
select 'expiry-flow', public.admin_open_moderation_case(
  '30000000-0000-0000-0000-000000000002',
  'fraud',
  'A separate documented moderation reason for expiry enforcement testing.'
);
reset role;

set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
do $$
declare v_case uuid;
begin
  select case_id into v_case from moderation_test_cases where label='expiry-flow';
  perform public.admin_decide_moderation_case(
    v_case, true, 'Independent approval for the expiry enforcement test.'
  );
end $$;
reset role;

update private.moderation_cases
set access_expires_at = now() - interval '1 minute'
where id = (select case_id from moderation_test_cases where label='expiry-flow');

set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false);
do $$
declare v_case uuid;
begin
  select case_id into v_case from moderation_test_cases where label='expiry-flow';
  begin
    perform * from public.admin_read_case_messages(v_case,100,0);
    raise exception using errcode = 'ZX001', message = 'expired case remained readable';
  exception when sqlstate '42501' then null;
  end;
end $$;
reset role;

\echo 'Moderation SQL authorization tests passed.'
