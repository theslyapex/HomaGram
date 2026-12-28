-- Restore the missing table privileges required by chat media attachments.
-- RLS policies remain responsible for restricting rows to active conversation
-- members and limiting inserts/deletes to the owning sender.
grant select, insert, delete on table public.message_attachments to authenticated;
