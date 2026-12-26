-- FCM HTTP v1 requires the registration token returned by
-- FirebaseMessaging.instance.getToken(), not a Firebase Installation ID.
alter table public.user_push_tokens rename column fid to token;

-- Existing values are Firebase Installation IDs and cannot be used as FCM
-- registration tokens. Devices will repopulate this table on next app launch.
delete from public.user_push_tokens;
