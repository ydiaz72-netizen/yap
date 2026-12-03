-- =====================================================================
-- PonteTalk · 🎓 Tutor Studio, step 2: Teacher Board (Track)
-- Run once in Supabase → SQL Editor, AFTER tutor_connect.sql. Safe to run again.
-- (Updated 2026-12-01: adds answers per day (14 days) and last week's totals for the charts. Run it again.)
-- (Updated 2026-12-03: p_lang can be several languages, comma-separated: 'es,en'. Run it again.)
--
-- What a tutor gets, only for ACTIVE students who AGREED (consent_at set):
--   per student, last 7 days: practice days, answers, % right, minutes,
--   results by grammar topic (skill), and their 6 latest mistakes.
-- Never: chats, messages, Desk notes, exchange partners. Never raw learn_log rows.
-- Plus: an optional group label per student ("Tuesday B1"), set by the tutor.
-- =====================================================================

create or replace function public.pt_tutor_board(p_tz text default 'Europe/Berlin', p_lang text default null)
returns setof jsonb language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid(); tz text := coalesce(nullif(p_tz,''),'Europe/Berlin'); lg text[] := (select array_agg(x) from unnest(string_to_array(nullif(replace(coalesce(p_lang,''),' ',''),''), ',')) x where x <> '');
begin
  if me is null then raise exception 'sign_in_required'; end if;
  if not exists (select 1 from profiles where id = me and tutor_on) then raise exception 'tutor_off'; end if;
  begin perform now() at time zone tz; exception when others then tz := 'Europe/Berlin'; end;
  return query
    with st as (
      select t.id, t.student, t.group_label, t.answered_at, t.created_at
        from tutor_students t
       where t.tutor = me and t.status = 'active' and t.consent_at is not null
         and not pt_blocked_between(me, t.student)),
    l14 as (
      select g.* from learn_log g join st on st.student = g.user_id
       where g.at > now() - interval '14 days' and (lg is null or coalesce(g.lang,'de') = any(lg))),
    l as (select * from l14 where l14.at > now() - interval '7 days'),
    lp as (select * from l14 where l14.at <= now() - interval '7 days')
    select pt_tutor_card(st.student) || jsonb_build_object(
        'id', st.id, 'group', st.group_label, 'since', coalesce(st.answered_at, st.created_at),
        'last_at', (select max(x.at) from learn_log x where x.user_id = st.student and (lg is null or coalesce(x.lang,'de') = any(lg))),
        'n',    (select count(*) from l where l.user_id = st.student),
        'ok',   (select count(*) from l where l.user_id = st.student and l.ok),
        'secs', (select coalesce(sum(l.secs),0) from l where l.user_id = st.student),
        'days', (select coalesce(jsonb_agg(distinct to_char(l.at at time zone tz,'YYYY-MM-DD')),'[]'::jsonb) from l where l.user_id = st.student),
        'perday',(select coalesce(jsonb_object_agg(d.day, d.n),'{}'::jsonb)
                    from (select to_char(x.at at time zone tz,'YYYY-MM-DD') as day, count(*) n from l14 x where x.user_id = st.student group by 1) d),
        'prev', (select jsonb_build_object('n', count(*), 'ok', count(*) filter (where lp.ok), 'secs', coalesce(sum(lp.secs),0),
                        'days', count(distinct (lp.at at time zone tz)::date)) from lp where lp.user_id = st.student),
        'langs',(select coalesce(jsonb_agg(distinct coalesce(l.lang,'de')),'[]'::jsonb) from l where l.user_id = st.student),
        'skills', (select coalesce(jsonb_agg(jsonb_build_object('s', s.skill, 'lang', s.lang, 'n', s.n, 'ok', s.k)),'[]'::jsonb)
                     from (select l.skill, coalesce(l.lang,'de') lang, count(*) n, count(*) filter (where l.ok) k
                             from l where l.user_id = st.student group by 1,2) s),
        'mist', (select coalesce(jsonb_agg(jsonb_build_object('s', m.skill, 'i', m.item, 'w', m.wrong, 'r', m.right_a, 'at', m.at) order by m.at desc),'[]'::jsonb)
                   from (select l.* from l where l.user_id = st.student and not l.ok and l.wrong is not null
                          order by l.at desc limit 6) m))
      from st
     order by st.group_label nulls last, st.answered_at desc
     limit 200;
end $$;

-- tutor sets / clears a group label on one of their students
create or replace function public.pt_tutor_label(p_id bigint, p_label text)
returns void language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); v text := nullif(left(trim(coalesce(p_label,'')), 40), '');
begin
  if me is null then raise exception 'sign_in_required'; end if;
  update tutor_students set group_label = v where id = p_id and tutor = me and status = 'active';
end $$;

grant execute on function public.pt_tutor_board(text, text), public.pt_tutor_label(bigint, text) to authenticated;
revoke execute on function public.pt_tutor_board(text, text), public.pt_tutor_label(bigint, text) from anon, public;
notify pgrst, 'reload schema';
