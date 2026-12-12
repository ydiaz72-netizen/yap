-- =====================================================================
-- PonteTalk · 🌉 Bridge Report, step 2: the numbers for "my report"
-- Needs: learn_log.sql. Run once in Supabase → SQL Editor. Safe to run again.
-- Returns this week (last 7 days) and the week before, for the signed-in learner only.
-- Update (mistakes): each mistake now has tries (x), misses (m), fixed (f) and your wrong answers (ws).
-- Update (languages): p_lang picks the language (de, es, en). Answers saved before languages existed count as German.
-- =====================================================================
drop function if exists public.pt_bridge_report(text);
create or replace function public.pt_bridge_report(p_tz text default 'Europe/Berlin', p_lang text default 'de')
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid(); tz text := coalesce(nullif(p_tz,''),'Europe/Berlin'); lg text := coalesce(nullif(p_lang,''),'de'); res jsonb;
begin
  if me is null then return null; end if;
  begin perform now() at time zone tz; exception when others then tz := 'Europe/Berlin'; end;
  with l as (select * from learn_log where user_id = me and coalesce(lang,'de') = lg and at > now() - interval '14 days'),
  wk as (select *, case when at > now() - interval '7 days' then 'cur' else 'prev' end as w from l)
  select jsonb_build_object(
    'cur',  (select jsonb_build_object('n', count(*), 'ok', count(*) filter (where ok),
               'days', count(distinct (at at time zone tz)::date), 'secs', coalesce(sum(secs),0),
               'words', count(distinct item) filter (where game='cards' and skill='vocab' and ok),
               'sent', count(*) filter (where game in ('sb','bb') and ok),
               'dayset', coalesce(jsonb_agg(distinct to_char(at at time zone tz,'YYYY-MM-DD')),'[]'::jsonb))
             from wk where w='cur'),
    'prev', (select jsonb_build_object('n', count(*), 'ok', count(*) filter (where ok),
               'days', count(distinct (at at time zone tz)::date), 'secs', coalesce(sum(secs),0))
             from wk where w='prev'),
    'skills', coalesce((select jsonb_agg(jsonb_build_object('s', skill, 'w', w, 'n', n, 'ok', k))
             from (select skill, w, count(*) n, count(*) filter (where ok) k from wk group by skill, w) x), '[]'::jsonb),
    -- every item you got wrong this week: tries, misses, your wrong answers, and whether you fixed it later
    'mist', coalesce((select jsonb_agg(jsonb_build_object('s', s, 'g', g, 'i', i, 'w', w, 'r', r, 'x', x, 'm', m, 'f', f, 'ws', ws, 'at', at)
               order by f, m desc, at desc)
             from (select (array_agg(skill order by at desc))[1] s, (array_agg(game order by at desc))[1] g,
                          (array_agg(item order by at desc) filter (where item is not null))[1] i,
                          (array_agg(wrong order by at desc) filter (where not ok and wrong is not null))[1] w,
                          (array_agg(right_a order by at desc) filter (where right_a is not null))[1] r,
                          count(*)::int x, count(*) filter (where not ok)::int m,
                          (array_agg(ok order by at desc))[1] f,
                          (select coalesce(jsonb_agg(v), '[]'::jsonb) from (select distinct unnest(array_agg(wrong) filter (where not ok and wrong is not null)) v limit 3) z) ws,
                          max(at) at
                     from wk where w = 'cur' and coalesce(nullif(item,''), right_a) is not null
                    group by skill, coalesce(nullif(item,''), right_a)
                   having count(*) filter (where not ok) > 0
                    order by bool_or(ok) , count(*) filter (where not ok) desc, max(at) desc
                    limit 20) m), '[]'::jsonb),
    'total', (select count(*) from learn_log where user_id = me and coalesce(lang,'de') = lg)
  ) into res;
  return res;
end $$;
revoke all on function public.pt_bridge_report(text, text) from anon;
grant execute on function public.pt_bridge_report(text, text) to authenticated;
notify pgrst, 'reload schema';
