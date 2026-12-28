-- Allow a comment author or the owner of the associated post/Reel to delete it.
DROP POLICY IF EXISTS "Users can delete their own comments" ON public.post_comments;
CREATE POLICY "Comment authors and post owners can delete comments"
ON public.post_comments
FOR DELETE
TO authenticated
USING (
  user_id = (SELECT auth.uid())
  OR EXISTS (
    SELECT 1
    FROM public.posts p
    WHERE p.id = post_comments.post_id
      AND p.author_id = (SELECT auth.uid())
  )
);

-- Let the post owner clean up audio attachments belonging to comments on their post.
DROP POLICY IF EXISTS "Users can delete their own post voice comments" ON storage.objects;
CREATE POLICY "Comment authors and post owners can delete post voice comments"
ON storage.objects
FOR DELETE
TO authenticated
USING (
  bucket_id = 'post-audio'
  AND EXISTS (
    SELECT 1
    FROM public.post_comments c
    JOIN public.posts p ON p.id = c.post_id
    WHERE c.audio_path = objects.name
      AND (c.user_id = (SELECT auth.uid()) OR p.author_id = (SELECT auth.uid()))
  )
);