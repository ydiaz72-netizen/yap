-- =====================================================================
-- PonteTalk · 🎓 Tutor Studio, step 3: Assign practice (Engage)
-- Run once in Supabase → SQL Editor, AFTER tutor_connect.sql and tutor_board.sql. Safe to run again.
--
-- A tutor gives practice to one student, a group or the whole class:
--   a real PonteTalk game, a language, an optional grammar topic, a goal (answers), a due date and a short note.
-- Progress counts by itself from the student's game answers (learn_log) since the task was given.
-- Easy reads and DTZ practice don't log answers, so there the student taps "Done".
-- (Updated 2026-12-01: each task also shows right / wrong, % right, time and the latest mistakes. Run it again.)
-- Only for ACTIVE students who AGREED. When a student leaves, their tasks disappear.
-- =====================================================================

create table if not exists public.tutor_tasks (
  id           bigserial primary key,
  link_id      bigint not null references public.tutor_students(id) on delete cascade,
  tutor        uuid not null references auth.users(id) on delete cascade,
  student      uuid not null references auth.users(id) on delete cascade,
  game         text not null check (game in ('sb','bb','conj','hangman','cards','split','read','dtz')),
  lang         text not null default 'de' check (lang in ('de','es','en')),
  skills       text[] not null default '{}',      -- raw learn_log skills to count; empty = any answer in that game
  label        text check (label is null or char_length(label) <= 80),
  goal         int not null default 10 check (goal between 1 and 100),
  due          date not null,
  note         text check (note is null or char_length(note) <= 200),
  created_at   timestamptz not null default now(),
  done_at      timestamptz,                        -- set by the student for read / dtz
  cancelled_at timestamptz
);
create index if not exists tutor_tasks_student on public.tutor_tasks (student, created_at desc);
create index if not exists tutor_tasks_tutor on public.tutor_tasks (tutor, created_at desc);
alter table public.tutor_tasks enable row level security;   -- no policies: functions only
revoke all on public.tutor_tasks from anon, authenticated;

-- answers that count towards a task
create or replace function public.pt_task_progress(t public.tutor_tasks)
returns int language sql stable security definer set search_path = public as $$
  select case when t.game in ('read','dtz') then (case when t.done_at is not null then t.goal else 0 end)
         else (select count(*)::int from learn_log l
                where l.user_id = t.student and l.at >= t.created_at and coalesce(l.lang,'de') = t.lang
                  and l.game = any(case when t.game = 'sb' then array['sb','sx'] else array[t.game] end)
                  and (cardinality(t.skills) = 0 or l.skill = any(t.skills))) end;
$$;

-- the answers behind a task (same filter as the progress): right / wrong and the latest mistakes
create or replace function public.pt_task_json(t public.tutor_tasks)
returns jsonb language sql stable security definer set search_path = public as $$
  with l as (
    select * from learn_log l
     where t.game not in ('read','dtz') and l.user_id = t.student and l.at >= t.created_at and coalesce(l.lang,'de') = t.lang
       and l.game = any(case when t.game = 'sb' then array['sb','sx'] else array[t.game] end)
       and (cardinality(t.skills) = 0 or l.skill = any(t.skills)))
  select jsonb_build_object('id', t.id, 'link_id', t.link_id, 'game', t.game, 'lang', t.lang, 'skills', to_jsonb(t.skills),
           'label', t.label, 'goal', t.goal, 'due', t.due, 'note', t.note, 'created_at', t.created_at,
           'done_at', t.done_at, 'progress', least(pt_task_progress(t), t.goal),
           'n', (select count(*) from l), 'ok', (select count(*) from l where l.ok),
           'secs', (select coalesce(sum(l.secs),0) from l), 'last_at', (select max(l.at) from l),
           'mist', coalesce((select jsonb_agg(jsonb_build_object('i', m.item, 'w', m.wrong, 'r', m.right_a, 'at', m.at) order by m.at desc)
                     from (select * from l where not l.ok order by l.at desc limit 8) m), '[]'::jsonb));
$$;

-- ---------- tutor: give practice ----------
create or replace function public.pt_tutor_assign(p_links bigint[], p_game text, p_lang text, p_skills text[],
  p_label text, p_goal int, p_due date, p_note text default null)
returns int language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); r record; v_id bigint; n int := 0;
  v_label text := nullif(left(trim(coalesce(p_label,'')),80),''); v_note text := nullif(left(trim(coalesce(p_note,'')),200),'');
begin
  if me is null then raise exception 'sign_in_required'; end if;
  if not exists (select 1 from profiles where id = me and tutor_on) then raise exception 'tutor_off'; end if;
  if pt_on_hold(me) then raise exception 'account_on_hold'; end if;
  if coalesce(cardinality(p_links),0) = 0 or cardinality(p_links) > 60 then raise exception 'task_who'; end if;
  if p_due is null or p_due < current_date or p_due > current_date + 60 then raise exception 'task_due'; end if;
  if (select count(*) from tutor_tasks where tutor = me and created_at > now() - interval '1 day') + cardinality(p_links) > 300 then
    raise exception 'slow_down'; end if;
  for r in select t.* from tutor_students t
            where t.id = any(p_links) and t.tutor = me and t.status = 'active' and t.consent_at is not null
              and not pt_blocked_between(me, t.student) loop
    insert into tutor_tasks(link_id, tutor, student, game, lang, skills, label, goal, due, note)
    values (r.id, me, r.student, p_game, coalesce(nullif(p_lang,''),'de'),
            coalesce((select array_agg(left(s,40)) from unnest(p_skills[1:30]) s where coalesce(s,'') <> ''), '{}'),
            v_label, greatest(1, least(coalesce(p_goal,10),100)), p_due, v_note)
    returning id into v_id;
    perform pt_notify(r.student, 'tutor_task', null, 'tutor_task:' || v_id::text,
      jsonb_build_object('from_user', me, 'task', v_id, 'game', p_game, 'label', v_label, 'due', p_due));
    n := n + 1;
  end loop;
  if n = 0 then raise exception 'task_who'; end if;
  return n;
end $$;

-- ---------- tutor: tasks of the last 30 days, with progress ----------
create or replace function public.pt_tutor_tasks()
returns setof jsonb language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'sign_in_required'; end if;
  return query
    select pt_task_json(t) from tutor_tasks t join tutor_students s on s.id = t.link_id
     where t.tutor = me and t.cancelled_at is null and s.status = 'active'
       and t.created_at > now() - interval '30 days'
     order by t.due, t.id
     limit 500;
end $$;

create or replace function public.pt_tutor_task_cancel(p_id bigint)
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'sign_in_required'; end if;
  update tutor_tasks set cancelled_at = now() where id = p_id and tutor = auth.uid() and cancelled_at is null;
end $$;

-- ---------- student: my practice from tutors ----------
create or replace function public.pt_my_tasks()
returns setof jsonb language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then return; end if;
  return query
    select pt_task_json(t) || jsonb_build_object('tutor', pt_tutor_card(t.tutor))
      from tutor_tasks t join tutor_students s on s.id = t.link_id
     where t.student = me and t.cancelled_at is null and s.status = 'active'
       and not pt_blocked_between(t.tutor, me)
       and t.created_at > now() - interval '30 days'
       and (pt_task_progress(t) < t.goal or t.due >= current_date - 1)
     order by t.due, t.id
     limit 30;
end $$;

-- student marks an Easy read / DTZ task as done
create or replace function public.pt_task_done(p_id bigint)
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'sign_in_required'; end if;
  update tutor_tasks set done_at = now()
   where id = p_id and student = auth.uid() and game in ('read','dtz') and done_at is null and cancelled_at is null;
end $$;

grant execute on function public.pt_tutor_assign(bigint[], text, text, text[], text, int, date, text), public.pt_tutor_tasks(),
  public.pt_tutor_task_cancel(bigint), public.pt_my_tasks(), public.pt_task_done(bigint) to authenticated;
revoke execute on function public.pt_tutor_assign(bigint[], text, text, text[], text, int, date, text), public.pt_tutor_tasks(),
  public.pt_tutor_task_cancel(bigint), public.pt_my_tasks(), public.pt_task_done(bigint) from anon, public;
revoke execute on function public.pt_task_progress(public.tutor_tasks), public.pt_task_json(public.tutor_tasks) from anon, authenticated, public;
notify pgrst, 'reload schema';
