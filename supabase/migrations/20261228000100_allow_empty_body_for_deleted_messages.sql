-- Soft-deleted messages intentionally clear their body.
-- Keep non-deleted user messages non-empty while allowing tombstones.
alter table public.messages
  drop constraint if exists messages_content_required;

alter table public.messages
  add constraint messages_content_required
  check (
    deleted_at is not null
    or message_type = 'system'
    or char_length(btrim(body)) > 0
  );
