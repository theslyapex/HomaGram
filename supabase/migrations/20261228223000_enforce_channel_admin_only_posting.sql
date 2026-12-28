-- Channel posting is restricted to channel owners and admins.
-- Regular channel members can read and engage with existing read-only features,
-- but cannot publish text, media, files, or voice messages.

DROP POLICY IF EXISTS "Active members can send messages as themselves" ON public.messages;
CREATE POLICY "Active members can send messages as themselves"
ON public.messages
FOR INSERT
TO authenticated
WITH CHECK (
  sender_id = (SELECT auth.uid())
  AND message_type <> 'system'
  AND EXISTS (
    SELECT 1
    FROM public.conversation_members cm
    WHERE cm.conversation_id = messages.conversation_id
      AND cm.user_id = (SELECT auth.uid())
      AND cm.left_at IS NULL
  )
  AND (
    NOT EXISTS (
      SELECT 1 FROM public.conversations c
      WHERE c.id = messages.conversation_id AND c.kind = 'channel'
    )
    OR EXISTS (
      SELECT 1
      FROM public.conversation_members cm
      JOIN public.channels ch ON ch.conversation_id = cm.conversation_id
      WHERE cm.conversation_id = messages.conversation_id
        AND cm.user_id = (SELECT auth.uid())
        AND cm.left_at IS NULL
        AND cm.role IN ('owner', 'admin')
    )
  )
  AND (
    NOT EXISTS (
      SELECT 1 FROM public.conversations c
      WHERE c.id = messages.conversation_id AND c.kind = 'group'
    )
    OR EXISTS (
      SELECT 1
      FROM public.conversation_members cm
      JOIN public.conversations c ON c.id = cm.conversation_id
      WHERE cm.conversation_id = messages.conversation_id
        AND cm.user_id = (SELECT auth.uid())
        AND cm.left_at IS NULL
        AND (
          cm.role IN ('owner', 'admin')
          OR (
            messages.message_type = ANY (ARRAY['image','video','audio','file'])
            AND c.members_can_send_media
          )
          OR (
            messages.message_type <> ALL (ARRAY['image','video','audio','file'])
            AND c.members_can_send_messages
          )
        )
    )
  )
  AND NOT EXISTS (
    SELECT 1
    FROM public.conversation_members cm
    JOIN public.user_blocks b
      ON (b.blocker_id = cm.user_id AND b.blocked_id = (SELECT auth.uid()))
      OR (b.blocker_id = (SELECT auth.uid()) AND b.blocked_id = cm.user_id)
    WHERE cm.conversation_id = messages.conversation_id
      AND cm.left_at IS NULL
      AND cm.user_id <> (SELECT auth.uid())
  )
);

DROP POLICY IF EXISTS "Chat members can upload their own media" ON storage.objects;
CREATE POLICY "Chat members can upload their own media"
ON storage.objects
FOR INSERT
TO authenticated
WITH CHECK (
  bucket_id = 'chat-media'
  AND split_part(name, '/', 2) = (SELECT auth.uid())::text
  AND CASE
    WHEN split_part(name, '/', 1) ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
     AND split_part(name, '/', 3) ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    THEN EXISTS (
      SELECT 1
      FROM public.messages m
      JOIN public.conversation_members cm ON cm.conversation_id = m.conversation_id
      JOIN public.conversations c ON c.id = m.conversation_id
      WHERE m.id = split_part(objects.name, '/', 3)::uuid
        AND m.conversation_id = split_part(objects.name, '/', 1)::uuid
        AND m.sender_id = (SELECT auth.uid())
        AND cm.user_id = (SELECT auth.uid())
        AND cm.left_at IS NULL
        AND (
          c.kind <> 'channel'
          OR cm.role IN ('owner', 'admin')
        )
    )
    ELSE false
  END
);