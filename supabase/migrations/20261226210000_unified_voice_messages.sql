-- Unified HomaGram voice messages for conversations and post comments.
alter table public.message_attachments
  add column if not exists duration_ms integer;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'message_attachments_duration_ms_check'
      and conrelid = 'public.message_attachments'::regclass
  ) then
    alter table public.message_attachments
      add constraint message_attachments_duration_ms_check
      check (duration_ms is null or duration_ms between 500 and 300000);
  end if;
end;
$$;

alter table public.post_comments
  alter column body drop not null,
  add column if not exists audio_path text,
  add column if not exists audio_duration_ms integer;

alter table public.post_comments
  drop constraint if exists post_comments_body_check;

alter table public.post_comments
  add constraint post_comments_content_check
  check (
    (body is not null and char_length(trim(body)) between 1 and 2000)
    or
    (audio_path is not null and audio_duration_ms between 500 and 300000)
  );

alter table public.post_comments
  add constraint post_comments_audio_duration_check
  check (audio_duration_ms is null or audio_duration_ms between 500 and 300000);

create index if not exists post_comments_audio_path_idx
  on public.post_comments(audio_path)
  where audio_path is not null;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'post-audio',
  'post-audio',
  false,
  15728640,
  array['audio/mp4']
)
on conflict (id) do update
set public = false,
    file_size_limit = 15728640,
    allowed_mime_types = array['audio/mp4'];

drop policy if exists "Users can upload their own post voice comments" on storage.objects;
create policy "Users can upload their own post voice comments"
on storage.objects for insert to authenticated
with check (
  bucket_id = 'post-audio'
  and (storage.foldername(name))[1] = (select auth.uid())::text
);

drop policy if exists "Users can read voice comments on readable posts" on storage.objects;
create policy "Users can read voice comments on readable posts"
on storage.objects for select to authenticated
using (
  bucket_id = 'post-audio'
  and exists (
    select 1
    from public.post_comments c
    join public.posts p on p.id = c.post_id
    where c.audio_path = name
      and (p.is_public = true or p.author_id = (select auth.uid()))
  )
);

drop policy if exists "Users can delete their own post voice comments" on storage.objects;
create policy "Users can delete their own post voice comments"
on storage.objects for delete to authenticated
using (
  bucket_id = 'post-audio'
  and (
    (storage.foldername(name))[1] = (select auth.uid())::text
    or exists (
      select 1
      from public.post_comments child
      join public.post_comments parent on parent.id = child.parent_id
      where child.audio_path = name
        and parent.user_id = (select auth.uid())
    )
  )
);
