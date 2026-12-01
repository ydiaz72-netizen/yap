-- =====================================================================
-- PonteTalk · 🎓 Tutor Studio: public teacher profile
-- Run once in Supabase → SQL Editor, AFTER the other tutor_*.sql files. Safe to run again.
--
-- A tutor fills in: headline, about me, languages they teach, levels, how they teach.
-- The profile is public only when the tutor switches it on (and Tutor Studio is on).
-- Anyone signed in can open it (pontetalk.setzio.com/?tutor=<id>), with the tutor's
-- upcoming PUBLIC sessions, so free sessions can bring in new students.
-- No prices, no payments, no outside links, no contact details.
-- =====================================================================

create table if not exists public.tutor_profiles (
  user_id     uuid primary key references auth.users(id) on delete cascade,
  headline    text check (headline is null or char_length(headline) <= 80),
  bio         text check (bio is null or char_length(bio) <= 800),
  teaches     text[] not null default '{}',     -- language codes, e.g. {de,es}
  levels      text[] not null default '{}',     -- A1 … C1
  formats     text[] not null default '{}',     -- one2one · group · free · exam · business · conversation
  visible     boolean not null default false,
  updated_at  timestamptz not null default now()
);
alter table public.tutor_profiles enable row level security;   -- no policies: functions only
revoke all on public.tutor_profiles from anon, authenticated;

create or replace function public.pt_tutor_profile_save(p_headline text, p_bio text, p_teaches text[], p_levels text[], p_formats text[], p_visible boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'sign_in_required'; end if;
  if not exists (select 1 from profiles where id = me and tutor_on) then raise exception 'tutor_off'; end if;
  insert into tutor_profiles(user_id, headline, bio, teaches, levels, formats, visible, updated_at)
  values (me,
    nullif(left(trim(coalesce(p_headline,'')),80),''),
    nullif(left(trim(coalesce(p_bio,'')),800),''),
    coalesce((select array_agg(distinct left(x,8)) from unnest(p_teaches[1:12]) x where x ~ '^[a-z]{2,3}(-[A-Za-z]{2,4})?$'), '{}'),
    coalesce((select array_agg(distinct x) from unnest(p_levels) x where x in ('A1','A2','B1','B2','C1','C2')), '{}'),
    coalesce((select array_agg(distinct x) from unnest(p_formats) x where x in ('one2one','group','free','exam','business','conversation')), '{}'),
    coalesce(p_visible,false), now())
  on conflict (user_id) do update set headline = excluded.headline, bio = excluded.bio, teaches = excluded.teaches,
    levels = excluded.levels, formats = excluded.formats, visible = excluded.visible, updated_at = now();
  return (select to_jsonb(t) - 'user_id' from tutor_profiles t where user_id = me);
end $$;

-- the tutor's own profile (for the editor), even when not public
create or replace function public.pt_tutor_profile_mine()
returns jsonb language sql stable security definer set search_path = public as $$
  select to_jsonb(t) - 'user_id' from tutor_profiles t where t.user_id = auth.uid();
$$;

-- a public profile: only when visible + Studio on, never for blocked people
create or replace function public.pt_tutor_profile(p_user uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid(); t tutor_profiles; res jsonb;
begin
  if me is null then raise exception 'sign_in_required'; end if;
  select * into t from tutor_profiles where user_id = p_user;
  if t.user_id is null or not (t.visible or p_user = me)
     or not exists (select 1 from profiles where id = p_user and tutor_on)
     or pt_blocked_between(me, p_user) then return null; end if;
  select pt_tutor_card(p_user) || jsonb_build_object(
      'headline', t.headline, 'bio', t.bio, 'teaches', to_jsonb(t.teaches), 'levels', to_jsonb(t.levels),
      'formats', to_jsonb(t.formats), 'visible', t.visible, 'mine', p_user = me,
      'hosted', (select count(*) from activities a where a.host_id = p_user and coalesce(a.status,'') <> 'cancelled' and a.starts_at <= now()),
      'since', (select min(a.starts_at) from activities a where a.host_id = p_user and coalesce(a.status,'') <> 'cancelled'),
      'sessions', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'title', a.title, 'starts_at', a.starts_at, 'duration_min', a.duration_min) order by a.starts_at)
                    from (select * from activities a where a.host_id = p_user and coalesce(a.status,'') <> 'cancelled'
                            and coalesce(a.visibility,'public') <> 'private' and a.starts_at > now()
                            and a.starts_at < now() + interval '30 days' order by a.starts_at limit 6) a), '[]'::jsonb),
      'link', (select t2.status from tutor_students t2 where t2.tutor = p_user and t2.student = me and t2.status in ('pending','active')),
      'can_request', p_user <> me and pt_tutor_met(p_user, me)
                     and not exists (select 1 from tutor_students t3 where t3.tutor = p_user and t3.student = me and t3.status in ('pending','active'))
    ) into res;
  return res;
end $$;

grant execute on function public.pt_tutor_profile_save(text, text, text[], text[], text[], boolean), public.pt_tutor_profile_mine(), public.pt_tutor_profile(uuid) to authenticated;
revoke execute on function public.pt_tutor_profile_save(text, text, text[], text[], text[], boolean), public.pt_tutor_profile_mine(), public.pt_tutor_profile(uuid) from anon, public;
notify pgrst, 'reload schema';
