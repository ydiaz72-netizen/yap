-- =====================================================================
-- PonteTalk · 🎓 Tutor Studio: 📄 export a student's mistakes for review
-- Run once in Supabase → SQL Editor, AFTER tutor_board.sql. Safe to run again.
--
-- A tutor gets up to 40 different mistakes of ONE of their students (last
-- 7, 14 or 30 days), newest first: the question, what the student answered,
-- the right answer and the topic. Same rules as the Teacher Board: only
-- ACTIVE students who AGREED (consent_at), never chats or notes, never
-- someone who blocked the tutor. The app turns it into a review sheet.
-- =====================================================================
create or replace function public.pt_tutor_mistakes(p_id bigint, p_days int default 30, p_lang text default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid(); stu uuid; d int := case when p_days in (7,14,30) then p_days else 30 end;
  lg text[] := (select array_agg(x) from unnest(string_to_array(nullif(replace(coalesce(p_lang,''),' ',''),''), ',')) x where x <> '');
begin
  if me is null then raise exception 'sign_in_required'; end if;
  if not exists (select 1 from profiles where id = me and tutor_on) then raise exception 'tutor_off'; end if;
  select t.student into stu from tutor_students t
   where t.id = p_id and t.tutor = me and t.status = 'active' and t.consent_at is not null;
  if stu is null or pt_blocked_between(me, stu) then raise exception 'not_your_student'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('s', m.skill, 'lang', coalesce(m.lang,'de'), 'i', m.item, 'w', m.wrong, 'r', m.right_a, 'at', m.at) order by m.at desc)
    from (select * from (select distinct on (coalesce(g.item, g.right_a)) g.*
                           from learn_log g
                          where g.user_id = stu and not g.ok and g.right_a is not null
                            and g.at > now() - make_interval(days => d)
                            and (lg is null or coalesce(g.lang,'de') = any(lg))
                          order by coalesce(g.item, g.right_a), g.at desc) u
          order by u.at desc limit 40) m), '[]'::jsonb);
end $$;
revoke all on function public.pt_tutor_mistakes(bigint, int, text) from public, anon;
grant execute on function public.pt_tutor_mistakes(bigint, int, text) to authenticated;
notify pgrst, 'reload schema';
