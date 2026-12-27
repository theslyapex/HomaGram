-- Public profile links for supported social platforms.
ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS social_links jsonb NOT NULL DEFAULT '{}'::jsonb;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid = 'public.profiles'::regclass
      AND conname = 'profiles_social_links_object_check'
  ) THEN
    ALTER TABLE public.profiles
      ADD CONSTRAINT profiles_social_links_object_check
      CHECK (jsonb_typeof(social_links) = 'object');
  END IF;
END $$;

COMMENT ON COLUMN public.profiles.social_links IS
  'Public profile links keyed by instagram, whatsapp, telegram, youtube, discord, and stream. URLs are validated by the client before save.';
