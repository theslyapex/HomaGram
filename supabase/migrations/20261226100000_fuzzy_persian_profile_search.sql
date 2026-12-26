-- Typo-tolerant Persian profile discovery.
create schema if not exists extensions;
create extension if not exists pg_trgm with schema extensions;

create or replace function public.normalize_profile_search_text(p_text text)
returns text
language sql
immutable
parallel safe
set search_path = ''
as $$
  select btrim(regexp_replace(
    translate(
      regexp_replace(
        coalesce(p_text, ''),
        '[ًٌٍَُِّْٰٖٓٔٗۖ-ۭـ]',
        '',
        'g'
      ),
      'يكۍىأإآٱة',
      'یکییAAAAه'
    ),
    '[[:space:]‌]+',
    '',
    'g'
  ));
$$;

create index if not exists profiles_display_name_trgm_idx
  on public.profiles using gin (public.normalize_profile_search_text(display_name) extensions.gin_trgm_ops);
create index if not exists profiles_username_trgm_idx
  on public.profiles using gin (username extensions.gin_trgm_ops);

create or replace function public.search_profiles_fuzzy(p_query text default '', p_limit integer default 20)
returns table (
  id uuid,
  username text,
  display_name text,
  avatar_path text
)
language sql
stable
security invoker
set search_path = ''
set pg_trgm.similarity_threshold = 0.12
as $$
  with input as (
    select public.normalize_profile_search_text(left(btrim(coalesce(p_query, '')), 80)) as q
  ),
  candidates as (
    select p.id, p.username, p.display_name, p.avatar_path,
      public.normalize_profile_search_text(p.display_name) as normalized_name,
      greatest(
        extensions.similarity(public.normalize_profile_search_text(p.display_name), input.q),
        extensions.similarity(p.username, lower(input.q))
      ) as match_score,
      case
        when public.normalize_profile_search_text(p.display_name) = input.q
          or lower(p.username) = lower(input.q) then 0
        when public.normalize_profile_search_text(p.display_name) like input.q || '%'
          or lower(p.username) like lower(input.q) || '%' then 1
        when public.normalize_profile_search_text(p.display_name) like '%' || input.q || '%'
          or lower(p.username) like '%' || lower(input.q) || '%' then 2
        else 3
      end as match_rank
    from public.profiles p
    cross join input
    where input.q <> ''
      and p.id <> (select auth.uid())
      and (
        public.normalize_profile_search_text(p.display_name) like '%' || input.q || '%'
        or lower(p.username) like '%' || lower(input.q) || '%'
        or public.normalize_profile_search_text(p.display_name) OPERATOR(extensions.%) input.q
        or p.username OPERATOR(extensions.%) lower(input.q)
      )
  )
  select c.id, c.username, c.display_name, c.avatar_path
  from candidates c
  order by c.match_rank, c.match_score desc, c.display_name
  limit greatest(1, least(coalesce(p_limit, 20), 30));
$$;

revoke all on function public.normalize_profile_search_text(text) from public, anon;
grant execute on function public.normalize_profile_search_text(text) to authenticated;
revoke all on function public.search_profiles_fuzzy(text, integer) from public, anon;
grant execute on function public.search_profiles_fuzzy(text, integer) to authenticated;
