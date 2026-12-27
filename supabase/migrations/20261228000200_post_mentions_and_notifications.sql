-- Persist selected @mentions for posts and reels, including caption edits.
create table if not exists public.post_mentions (
  id uuid primary key default gen_random_uuid(),
  post_id uuid not null references public.posts(id) on delete cascade,
  mentioned_user_id uuid not null references public.profiles(id) on delete cascade,
  mentioned_by uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  constraint post_mentions_unique unique (post_id, mentioned_user_id),
  constraint post_mentions_not_self check (mentioned_user_id <> mentioned_by)
);

create index if not exists post_mentions_user_created_idx
  on public.post_mentions (mentioned_user_id, created_at desc);
create index if not exists post_mentions_post_idx
  on public.post_mentions (post_id);

alter table public.post_mentions enable row level security;
drop policy if exists "Users can read post mentions involving them" on public.post_mentions;
create policy "Users can read post mentions involving them"
on public.post_mentions for select to authenticated
using (mentioned_user_id = (select auth.uid()) or mentioned_by = (select auth.uid()));

grant select on public.post_mentions to authenticated;
revoke all on public.post_mentions from anon;

alter table public.notifications drop constraint if exists notifications_type_check;
alter table public.notifications add constraint notifications_type_check
check (type = any (array[
  'follow','post_like','post_comment','comment_reply','post_repost',
  'story_reaction','message_new','support_message','support_reply',
  'verification_update','moderation_notice','report_reviewed',
  'story_mention','post_mention'
]::text[]));

create or replace function private.sync_post_mentions()
returns trigger
language plpgsql
security definer
set search_path = public, private, pg_temp
as $$
declare
  v_match text[];
  v_user_id uuid;
  v_username text;
  v_inserted integer;
begin
  if tg_op = 'UPDATE' then
    delete from public.post_mentions where post_id = new.id;
  end if;

  for v_match in
    select regexp_matches(coalesce(new.caption, ''), '(^|[^a-zA-Z0-9_])@([a-z0-9_]{3,24})', 'gi')
  loop
    v_username := lower(v_match[2]);
    select p.id into v_user_id
      from public.profiles p
      where lower(p.username) = v_username
      limit 1;

    if v_user_id is not null and v_user_id <> new.author_id then
      insert into public.post_mentions(post_id, mentioned_user_id, mentioned_by)
      values (new.id, v_user_id, new.author_id)
      on conflict (post_id, mentioned_user_id) do nothing;

      get diagnostics v_inserted = row_count;
      if v_inserted > 0 and coalesce((
        select pref.social_enabled
        from public.user_notification_preferences pref
        where pref.user_id = v_user_id
      ), true) then
        insert into public.notifications(
          recipient_id, actor_id, type, entity_id, entity_type, message
        ) values (
          v_user_id, new.author_id, 'post_mention', new.id, 'post',
          'شما را در یک پست یا ریلز منشن کرد.'
        );
      end if;
    end if;
    v_user_id := null;
  end loop;

  return new;
end;
$$;

revoke all on function private.sync_post_mentions() from public, anon, authenticated;
drop trigger if exists post_mentions_after_write on public.posts;
create trigger post_mentions_after_write
after insert or update of caption on public.posts
for each row execute function private.sync_post_mentions();
