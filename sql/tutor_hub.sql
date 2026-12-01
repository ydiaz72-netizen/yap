-- =====================================================================
-- PonteTalk · 🎓 Teacher Hub: students find teachers by language, level, lesson type and availability
-- Run once in Supabase → SQL Editor, AFTER tutor_profile.sql and tutor_connect.sql. Safe to run again.
--
-- Teachers set a simple weekly schedule (morning / afternoon / evening per weekday, in their time zone)
-- and can block out dates or parts of days (holidays, appointments).
-- Only approved teachers with a visible profile are listed. Students can request lessons from the Hub
-- (the teacher still accepts or declines; she can switch "requests from the Hub" off).
-- A student can have at most 3 open requests at a time. No prices: PonteTalk doesn't handle payments.
-- =====================================================================

alter table public.tutor_profiles add column if not exists slots text[] not null default '{}';
alter table public.tutor_profiles add column if not exists tz text not null default 'Europe/Berlin';
alter table public.tutor_profiles add column if not exists open_requests boolean not null default true;

create table if not exists public.tutor_away (
  id      bigserial primary key,
  tutor   uuid not null references auth.users(id) on delete cascade,
  from_d  date not null,
  to_d    date not null,
  parts   text[] not null default '{}',      -- empty = whole day; else any of m / a / e
  note    text check (note is null or char_length(note) <= 60),
  check (to_d >= from_d and to_d - from_d <= 366)
);
create index if not exists tutor_away_tutor on public.tutor_away (tutor, to_d);
alter table public.tutor_away enable row level security;
revoke all on public.tutor_away from anon, authenticated;

-- open for requests from strangers via the Hub?
create or replace function public.pt_tutor_hub_open(p_tutor uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from tutor_profiles t join profiles p on p.id = t.user_id
                  where t.user_id = p_tutor and t.visible and t.open_requests and p.tutor_on and p.adult_confirmed_at is not null)
     and not pt_on_hold(p_tutor);
$$;

-- free slots in the next 7 days (teacher's time zone), minus blocked-out dates / parts: ["2026-12-02:e", …]
create or replace function public.pt_tutor_week(p_tutor uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  with t as (select coalesce(slots,'{}') slots, coalesce(tz,'Europe/Berlin') tz from tutor_profiles where user_id = p_tutor),
  d as (select ((now() at time zone t.tz)::date + g) dd, t.slots from t, generate_series(0,6) g)
  select coalesce(jsonb_agg(to_char(d.dd,'YYYY-MM-DD') || ':' || pa order by d.dd, array_position(array['m','a','e'], pa)), '[]'::jsonb)
    from d, unnest(array['m','a','e']) pa
   where (extract(isodow from d.dd)::int::text || pa) = any(d.slots)
     and not exists (select 1 from tutor_away w where w.tutor = p_tutor and d.dd between w.from_d and w.to_d
                       and (cardinality(w.parts) = 0 or pa = any(w.parts)));
$$;

-- teacher: weekly schedule, time zone, Hub requests on/off
create or replace function public.pt_tutor_hours_save(p_slots text[], p_tz text, p_open boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); v_tz text := coalesce(nullif(trim(p_tz),''),'Europe/Berlin');
begin
  if me is null then raise exception 'sign_in_required'; end if;
  if not exists (select 1 from profiles where id = me and tutor_on) then raise exception 'tutor_off'; end if;
  if not exists (select 1 from pg_timezone_names where name = v_tz) then v_tz := 'Europe/Berlin'; end if;
  insert into tutor_profiles(user_id, slots, tz, open_requests) values (me,
    coalesce((select array_agg(distinct x) from unnest(p_slots) x where x ~ '^[1-7][mae]$'), '{}'), v_tz, coalesce(p_open,true))
  on conflict (user_id) do update set slots = excluded.slots, tz = excluded.tz, open_requests = excluded.open_requests, updated_at = now();
  return (select to_jsonb(t) - 'user_id' from tutor_profiles t where user_id = me);
end $$;

-- teacher: block out dates (whole day or morning / afternoon / evening)
create or replace function public.pt_tutor_away_add(p_from date, p_to date, p_parts text[], p_note text)
returns bigint language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); v_id bigint;
begin
  if me is null then raise exception 'sign_in_required'; end if;
  if not exists (select 1 from profiles where id = me and tutor_on) then raise exception 'tutor_off'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 366 or p_to < current_date - 1 then raise exception 'away_dates'; end if;
  if (select count(*) from tutor_away where tutor = me and to_d >= current_date) >= 30 then raise exception 'slow_down'; end if;
  insert into tutor_away(tutor, from_d, to_d, parts, note) values (me, p_from, p_to,
    coalesce((select array_agg(distinct x) from unnest(p_parts) x where x in ('m','a','e')), '{}'), nullif(left(trim(coalesce(p_note,'')),60),''))
  returning id into v_id;
  return v_id;
end $$;

create or replace function public.pt_tutor_away_delete(p_id bigint)
returns void language sql security definer set search_path = public as $$
  delete from tutor_away where id = p_id and tutor = auth.uid();
$$;

create or replace function public.pt_tutor_away_mine()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'from', from_d, 'to', to_d, 'parts', to_jsonb(parts), 'note', note) order by from_d), '[]'::jsonb)
    from tutor_away where tutor = auth.uid() and to_d >= current_date - 1;
$$;

-- students: the Hub. Filters are optional. p_dow 1–7 (Mon–Sun), p_part m / a / e, p_week = free in the next 7 days
create or replace function public.pt_tutor_hub(p_lang text default null, p_level text default null, p_format text default null,
                                               p_dow int default null, p_part text default null, p_week boolean default false)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'sign_in_required'; end if;
  return coalesce((select jsonb_agg(x.j order by x.free desc, x.nexts nulls last, x.upd desc) from (
    select pt_tutor_card(t.user_id) || jsonb_build_object(
             'headline', t.headline, 'teaches', to_jsonb(t.teaches), 'levels', to_jsonb(t.levels), 'formats', to_jsonb(t.formats),
             'slots', to_jsonb(t.slots), 'tz', t.tz, 'open', t.open_requests, 'met', pt_tutor_met(t.user_id, me),
             'link', (select s.status from tutor_students s where s.tutor = t.user_id and s.student = me and s.status in ('pending','active')),
             'week', w.wk, 'next', ns.n) j,
           (jsonb_array_length(w.wk) > 0) free, (ns.n->>'starts_at')::timestamptz nexts, t.updated_at upd
      from tutor_profiles t join profiles p on p.id = t.user_id
      cross join lateral (select pt_tutor_week(t.user_id) wk) w
      left join lateral (select jsonb_build_object('id', a.id, 'title', a.title, 'starts_at', a.starts_at) n
                           from activities a where a.host_id = t.user_id and coalesce(a.status,'') <> 'cancelled'
                            and coalesce(a.visibility,'public') <> 'private' and a.starts_at > now() order by a.starts_at limit 1) ns on true
     where t.visible and p.tutor_on and p.adult_confirmed_at is not null and t.user_id <> me
       and not pt_on_hold(t.user_id) and not pt_blocked_between(me, t.user_id)
       and (p_lang is null or p_lang = any(t.teaches))
       and (p_level is null or p_level = any(t.levels))
       and (p_format is null or p_format = any(t.formats))
       and (p_dow is null or exists (select 1 from unnest(t.slots) s where left(s,1) = p_dow::text and (p_part is null or right(s,1) = p_part)))
       and (p_part is null or p_dow is not null or exists (select 1 from unnest(t.slots) s where right(s,1) = p_part))
       and (not coalesce(p_week,false) or jsonb_array_length(w.wk) > 0)
     limit 200) x), '[]'::jsonb);
end $$;

-- requests: met in a session OR teacher is open on the Hub (max 3 open requests per student)
create or replace function public.pt_tutor_request(p_tutor uuid)
returns bigint language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); v_id bigint;
begin
  if me is null then raise exception 'sign_in_required'; end if;
  if not exists (select 1 from profiles where id = me and adult_confirmed_at is not null) then raise exception 'adult_required'; end if;
  if pt_on_hold(me) then raise exception 'account_on_hold'; end if;
  if pt_blocked_between(me, p_tutor) then raise exception 'blocked_user'; end if;
  if not exists (select 1 from profiles where id = p_tutor and tutor_on and adult_confirmed_at is not null)
     or not (pt_tutor_met(p_tutor, me) or pt_tutor_hub_open(p_tutor)) then raise exception 'tutor_not_available'; end if;
  -- Teacher Hub: max 3 open requests at a time, so nobody can spam teachers
  if (select count(*) from tutor_students where student = me and status = 'pending' and started_by = 'student') >= 3 then raise exception 'slow_down'; end if;
  if exists (select 1 from tutor_students where tutor = p_tutor and student = me and status in ('pending','active')) then
    raise exception 'tutor_already'; end if;
  -- a student may ask again after an earlier link was declined or ended (a tutor can't re-invite)
  update tutor_students set status = 'pending', started_by = 'student', consent_at = now(), created_at = now(),
         answered_at = null, ended_at = null
   where tutor = p_tutor and student = me returning id into v_id;
  if v_id is null then
    insert into tutor_students(tutor, student, started_by, consent_at) values (p_tutor, me, 'student', now()) returning id into v_id;
  end if;
  perform pt_notify(p_tutor, 'tutor_request', null, 'tutor_request:' || v_id::text || ':' || extract(epoch from now())::bigint::text, jsonb_build_object('from_user', me, 'link', v_id));
  return v_id;
end $$;

-- public profile: + schedule, blocked-out dates, this week, and "Request lessons" for Hub teachers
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
      'slots', to_jsonb(coalesce(t.slots,'{}')), 'tz', coalesce(t.tz,'Europe/Berlin'), 'open', coalesce(t.open_requests,true),
      'away', coalesce((select jsonb_agg(jsonb_build_object('from', w.from_d, 'to', w.to_d, 'parts', to_jsonb(w.parts)) order by w.from_d)
                  from tutor_away w where w.tutor = p_user and w.to_d >= (now() at time zone coalesce(t.tz,'Europe/Berlin'))::date), '[]'::jsonb),
      'week', pt_tutor_week(p_user),
      'can_request', p_user <> me and (pt_tutor_met(p_user, me) or pt_tutor_hub_open(p_user))
                     and not exists (select 1 from tutor_students t3 where t3.tutor = p_user and t3.student = me and t3.status in ('pending','active'))
    ) into res;
  return res;
end $$;

revoke execute on function public.pt_tutor_hub_open(uuid), public.pt_tutor_week(uuid) from anon, authenticated, public;
grant execute on function public.pt_tutor_hours_save(text[],text,boolean), public.pt_tutor_away_add(date,date,text[],text), public.pt_tutor_away_delete(bigint),
  public.pt_tutor_away_mine(), public.pt_tutor_hub(text,text,text,int,text,boolean), public.pt_tutor_request(uuid), public.pt_tutor_profile(uuid) to authenticated;
revoke execute on function public.pt_tutor_hours_save(text[],text,boolean), public.pt_tutor_away_add(date,date,text[],text), public.pt_tutor_away_delete(bigint),
  public.pt_tutor_away_mine(), public.pt_tutor_hub(text,text,text,int,text,boolean), public.pt_tutor_request(uuid), public.pt_tutor_profile(uuid) from anon, public;
notify pgrst, 'reload schema';
