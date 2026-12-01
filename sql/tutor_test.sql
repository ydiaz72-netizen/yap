-- =====================================================================
-- PonteTalk · 📝 Quiz bank step 3: 📋 TESTS
-- Run once in Supabase → SQL Editor, AFTER tutor_quiz.sql and lesson_quiz.sql. Safe to run again.
-- (If you ever re-run tutor_quiz.sql or lesson_quiz.sql, run this file again after them.)
--
-- A quiz can now be a TEST:
--   * one attempt, optional time limit (5–180 min). Answers auto-save; when time is up, what was written is handed in.
--   * new question type ✍️ written answer { "t":"write", "q":"…", "pts":4, "model":"sample answer for the tutor" }
--     graded by the tutor (0…pts). Every question can have points (default 1).
--   * students see NO score and NO answers until the tutor taps "Release results" (they get a bell).
-- Quizzes keep working exactly as before (retries, best score counts).
-- =====================================================================

-- notification kind
do $$
declare ks text[]; def text;
begin
  select pg_get_constraintdef(oid) into def from pg_constraint where conname = 'notifications_kind_check' and conrelid = 'public.notifications'::regclass;
  select array(select distinct k from unnest(
      coalesce(string_to_array((regexp_match(coalesce(def,''), '\{([^}]*)\}'))[1], ','), '{}')
      || array['seat_offer','join_request','approved','declined','cancelled','reminder_24h','reminder_15m','new_joiner','changed','invited',
               'chat','report','session_match','reschedule','reminder_prep','word_fixed','echo_new','echo_result','duel_done','new_member',
               'tutor_invite','tutor_request','tutor_yes','tutor_task','tutor_nudge','tutor_post','tutor_apply','tutor_decided','board_new','battle_new','board_live','quiz_new','test_result']
      || coalesce((select array_agg(distinct kind) from public.notifications where kind is not null), '{}')) k where k <> '') into ks;
  alter table public.notifications drop constraint if exists notifications_kind_check;
  execute format('alter table public.notifications add constraint notifications_kind_check check (kind = any (%L::text[]))', ks);
end $$;

alter table public.tutor_quizzes add column if not exists mins int check (mins is null or mins between 5 and 180);
alter table public.tutor_quiz_assign add column if not exists kind text not null default 'quiz' check (kind in ('quiz','test'));
alter table public.tutor_quiz_assign add column if not exists mins int;
alter table public.tutor_quiz_assign add column if not exists released_at timestamptz;
alter table public.tutor_quiz_attempts add column if not exists status text not null default 'submitted' check (status in ('started','submitted'));
alter table public.tutor_quiz_attempts add column if not exists started_at timestamptz;
alter table public.tutor_quiz_attempts add column if not exists grades jsonb;         -- { "3": 2, "5": 4 } points for written answers (question index → points)
alter table public.tutor_quiz_attempts add column if not exists feedback text check (feedback is null or char_length(feedback) <= 1000);
alter table public.tutor_quiz_attempts add column if not exists graded_at timestamptz;

-- ---------- questions: + written answers, + points ----------
create or replace function public.pt_tq_clean(p jsonb)
returns jsonb language plpgsql immutable set search_path = public as $$
declare out jsonb := '[]'; x jsonb; t text; o jsonb; a jsonb; n int; pts int;
begin
  if jsonb_typeof(p) <> 'array' then raise exception 'quiz_questions'; end if;
  for x in select v from jsonb_array_elements(p) v limit 50 loop
    t := x->>'t';
    if nullif(trim(coalesce(x->>'q','')),'') is null then continue; end if;
    pts := case when (x->>'pts') ~ '^\d+$' then least(greatest((x->>'pts')::int,1),10) else case when t = 'write' then 2 else 1 end end;
    if t = 'mc' then
      select coalesce(jsonb_agg(left(trim(v #>> '{}'),120) order by i), '[]') into o
        from jsonb_array_elements(coalesce(x->'o','[]')) with ordinality e(v,i) where i <= 6 and trim(v #>> '{}') <> '';
      n := jsonb_array_length(o);
      if n < 2 or (x->>'a') !~ '^\d+$' or (x->>'a')::int >= n then raise exception 'quiz_mc'; end if;
      a := to_jsonb((x->>'a')::int);
    elsif t = 'tf' then
      if jsonb_typeof(x->'a') <> 'boolean' then raise exception 'quiz_tf'; end if;
      o := null; a := x->'a';
    elsif t = 'gap' then
      select coalesce(jsonb_agg(left(trim(v #>> '{}'),80)), '[]') into a
        from (select v from jsonb_array_elements(case jsonb_typeof(x->'a') when 'array' then x->'a' else jsonb_build_array(x->'a') end) v limit 5) q where trim(v #>> '{}') <> '';
      if jsonb_array_length(a) = 0 then raise exception 'quiz_gap'; end if;
      o := null;
    elsif t = 'write' then
      o := null; a := null;
    else continue;
    end if;
    out := out || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('t', t, 'q', left(trim(x->>'q'),300), 'o', o, 'a', a, 'pts', case when pts <> 1 or t = 'write' then pts end,
             'model', case when t = 'write' then nullif(left(trim(coalesce(x->>'model','')),1000),'') end,
             'why', nullif(left(trim(coalesce(x->>'why','')),300),''))));
  end loop;
  if jsonb_array_length(out) = 0 then raise exception 'quiz_empty'; end if;
  return out;
end $$;

-- students never get answers, model answers or explanations before results
create or replace function public.pt_tq_strip(p jsonb)
returns jsonb language sql immutable as $$
  select coalesce(jsonb_agg((x - 'a' - 'why' - 'model') order by i), '[]') from jsonb_array_elements(p) with ordinality e(x,i);
$$;

-- points: auto-checked questions now; written answers wait for the tutor (p_grades: {"idx": points})
create or replace function public.pt_tq_score(p_q jsonb, p_ans jsonb, p_grades jsonb default null)
returns jsonb language plpgsql immutable set search_path = public as $$
declare det jsonb := '[]'; x jsonb; i int := 0; g jsonb; ok boolean; near boolean; sc int := 0; tot int := 0; pts int; got int; pend int := 0;
begin
  for x in select v from jsonb_array_elements(p_q) v loop
    g := coalesce(p_ans -> i, 'null'); ok := false; near := false; pts := coalesce((x->>'pts')::int, 1); got := 0;
    if x->>'t' = 'write' then
      if p_grades ? i::text then got := least(greatest((p_grades->>i::text)::int,0),pts); ok := got = pts;
      elsif jsonb_typeof(g) = 'string' and trim(g #>> '{}') <> '' then ok := null; pend := pend + 1;
      else ok := false; end if;   -- left empty = 0 points, nothing to grade
      sc := sc + got; tot := tot + pts;
      det := det || jsonb_build_array(jsonb_build_object('ok', ok, 'near', false, 'pts', pts, 'got', got, 'pending', ok is null));
    else
      if x->>'t' = 'mc' then ok := jsonb_typeof(g) = 'number' and g::text::int = (x->>'a')::int;
      elsif x->>'t' = 'tf' then ok := jsonb_typeof(g) = 'boolean' and g = x->'a';
      elsif x->>'t' = 'gap' and jsonb_typeof(g) = 'string' then
        ok := exists (select 1 from jsonb_array_elements_text(x->'a') r where pt_tq_norm(r,false) = pt_tq_norm(g #>> '{}', false));
        if not ok then near := exists (select 1 from jsonb_array_elements_text(x->'a') r where pt_tq_norm(r,true) = pt_tq_norm(g #>> '{}', true) and pt_tq_norm(r,true) <> ''); ok := near; end if;
      end if;
      if ok then sc := sc + pts; got := pts; end if; tot := tot + pts;
      det := det || jsonb_build_array(jsonb_build_object('ok', ok, 'near', near, 'pts', pts, 'got', got));
    end if;
    i := i + 1;
  end loop;
  return jsonb_build_object('score', sc, 'total', tot, 'details', det, 'pending', pend);
end $$;

-- ---------- tutor: save (now with kind + time limit) ----------
drop function if exists public.pt_tq_save(bigint, text, text, text, text, jsonb);
create or replace function public.pt_tq_save(p_id bigint, p_title text, p_lang text, p_level text, p_topic text, p_questions jsonb,
                                             p_kind text default 'quiz', p_mins int default null)
returns bigint language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); q jsonb; v_id bigint; k text := case when p_kind = 'test' then 'test' else 'quiz' end;
  m int := case when k = 'test' and coalesce(p_mins,0) > 0 then least(greatest(p_mins,5),180) end;
begin
  if me is null then raise exception 'sign_in_required'; end if;
  if not exists (select 1 from profiles where id = me and tutor_on) then raise exception 'tutor_off'; end if;
  q := pt_tq_clean(p_questions);
  if k = 'quiz' and exists (select 1 from jsonb_array_elements(q) x where x->>'t' = 'write') then raise exception 'quiz_write_test_only'; end if;
  if nullif(trim(coalesce(p_title,'')),'') is null then raise exception 'quiz_title'; end if;
  if p_id is null then
    if (select count(*) from tutor_quizzes where tutor = me and not archived) >= 300 then raise exception 'slow_down'; end if;
    insert into tutor_quizzes(tutor, title, lang, level, topic, questions, kind, mins)
    values (me, left(trim(p_title),80), nullif(left(p_lang,8),''), nullif(p_level,''), nullif(left(trim(coalesce(p_topic,'')),60),''), q, k, m) returning id into v_id;
  else
    update tutor_quizzes set title = left(trim(p_title),80), lang = nullif(left(p_lang,8),''), level = nullif(p_level,''),
           topic = nullif(left(trim(coalesce(p_topic,'')),60),''), questions = q, kind = k, mins = m, updated_at = now()
     where id = p_id and tutor = me and not archived returning id into v_id;
    if v_id is null then raise exception 'not_found'; end if;
  end if;
  return v_id;
end $$;

-- assign: copies kind + time limit too
create or replace function public.pt_tq_assign(p_quiz bigint, p_group bigint, p_link bigint, p_due timestamptz)
returns bigint language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); q tutor_quizzes; v_id bigint; u uuid;
begin
  select * into q from tutor_quizzes where id = p_quiz and tutor = me and not archived;
  if q.id is null then raise exception 'not_found'; end if;
  if (p_group is null) = (p_link is null) then raise exception 'quiz_target'; end if;
  if p_group is not null and not exists (select 1 from tutor_groups where id = p_group and tutor = me) then raise exception 'not_found'; end if;
  if p_link is not null and not exists (select 1 from tutor_students where id = p_link and tutor = me and status = 'active' and consent_at is not null) then raise exception 'not_found'; end if;
  if (select count(*) from tutor_quiz_assign where tutor = me and created_at > now() - interval '1 day') >= 60 then raise exception 'slow_down'; end if;
  insert into tutor_quiz_assign(quiz_id, tutor, group_id, link_id, title, lang, questions, due_at, kind, mins)
  values (q.id, me, p_group, p_link, q.title, q.lang, q.questions, case when p_due > now() then p_due end, q.kind, q.mins) returning id into v_id;
  for u in select s.student from tutor_students s where s.tutor = me and s.status = 'active' and s.consent_at is not null
            and ((p_link is not null and s.id = p_link) or (p_group is not null and s.group_id = p_group)) loop
    continue when pt_blocked_between(me, u);
    perform pt_notify(u, 'quiz_new', null, 'quiz_new:' || v_id::text || ':' || u::text, jsonb_build_object('from_user', me, 'assign', v_id, 'title', q.title, 'kind', q.kind));
  end loop;
  return v_id;
end $$;

create or replace function public.pt_tq_live_start(p_board bigint, p_quiz bigint, p_mins int)
returns bigint language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); b lesson_boards; q tutor_quizzes; v_id bigint;
begin
  select * into b from lesson_boards where id = p_board and tutor = me;
  if b.id is null then raise exception 'not_found'; end if;
  if b.status <> 'live' then raise exception 'board_closed'; end if;
  select * into q from tutor_quizzes where id = p_quiz and tutor = me and not archived;
  if q.id is null then raise exception 'not_found'; end if;
  if q.kind = 'test' then raise exception 'test_not_live'; end if;
  if exists (select 1 from tutor_quiz_assign a where a.board_id = b.id and a.removed_at is null and pt_tq_live_open(a)) then raise exception 'quiz_open'; end if;
  insert into tutor_quiz_assign(quiz_id, tutor, board_id, title, lang, questions, live, closes_at)
  values (q.id, me, b.id, q.title, q.lang, q.questions, 'open',
          case when coalesce(p_mins,0) > 0 then now() + make_interval(mins => least(p_mins,10)) end) returning id into v_id;
  return v_id;
end $$;

-- ---------- test helpers ----------
create or replace function public.pt_tq_deadline(a public.tutor_quiz_assign, t public.tutor_quiz_attempts)
returns timestamptz language sql immutable as $$
  select case when a.mins is not null and t.started_at is not null then t.started_at + make_interval(mins => a.mins) end;
$$;

-- hand in tests whose time ran out (2 minutes grace for slow connections), with what was auto-saved
create or replace function public.pt_tq_finalize(p_assign bigint)
returns void language plpgsql security definer set search_path = public as $$
declare a tutor_quiz_assign; t tutor_quiz_attempts; r jsonb;
begin
  select * into a from tutor_quiz_assign where id = p_assign;
  if a.id is null or a.kind <> 'test' or a.mins is null then return; end if;
  for t in select * from tutor_quiz_attempts where assign_id = a.id and status = 'started'
            and started_at + make_interval(mins => a.mins) + interval '2 minutes' < now() loop
    r := pt_tq_score(a.questions, t.answers);
    update tutor_quiz_attempts set status = 'submitted', details = r->'details', score = (r->>'score')::int, total = (r->>'total')::int,
           secs = a.mins * 60, created_at = now() where id = t.id;
  end loop;
end $$;

-- student: start the test (starts the clock) — returns the questions, deadline and any saved answers
create or replace function public.pt_tq_test_start(p_assign bigint)
returns jsonb language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); a tutor_quiz_assign; t tutor_quiz_attempts;
begin
  select * into a from tutor_quiz_assign where id = p_assign;
  if a.id is null or a.kind <> 'test' or not pt_tq_can_take(a, me) then raise exception 'not_found'; end if;
  perform pt_tq_finalize(a.id);
  select * into t from tutor_quiz_attempts where assign_id = a.id and user_id = me;
  if t.id is not null and t.status = 'submitted' then raise exception 'test_done'; end if;
  if t.id is null then
    insert into tutor_quiz_attempts(assign_id, user_id, answers, details, score, total, status, started_at)
    values (a.id, me, '[]', '[]', 0, 0, 'started', now()) returning * into t;
  end if;
  return jsonb_build_object('id', a.id, 'title', a.title, 'lang', a.lang, 'kind', 'test', 'mins', a.mins,
    'deadline', pt_tq_deadline(a, t), 'now', now(), 'answers', t.answers, 'questions', pt_tq_strip(a.questions));
end $$;

-- student: auto-save while writing
create or replace function public.pt_tq_test_save(p_assign bigint, p_answers jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); a tutor_quiz_assign;
begin
  select * into a from tutor_quiz_assign where id = p_assign;
  if a.id is null or a.kind <> 'test' or not pt_tq_can_take(a, me) or jsonb_typeof(p_answers) <> 'array' then raise exception 'not_found'; end if;
  update tutor_quiz_attempts t set answers = p_answers
   where t.assign_id = a.id and t.user_id = me and t.status = 'started'
     and (a.mins is null or now() <= t.started_at + make_interval(mins => a.mins) + interval '2 minutes');
end $$;

-- ---------- take / submit (quizzes as before, tests one attempt) ----------
create or replace function public.pt_tq_take(p_assign bigint)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare a tutor_quiz_assign; t tutor_quiz_attempts;
begin
  select * into a from tutor_quiz_assign where id = p_assign;
  if a.id is null or not pt_tq_can_take(a, auth.uid()) then raise exception 'not_found'; end if;
  if a.kind = 'test' then
    select * into t from tutor_quiz_attempts where assign_id = a.id and user_id = auth.uid();
    -- before starting: only the intro (number of questions, time limit); the questions come with pt_tq_test_start
    return jsonb_build_object('id', a.id, 'title', a.title, 'lang', a.lang, 'kind', 'test', 'mins', a.mins, 'n', jsonb_array_length(a.questions),
      'points', (select sum(coalesce((x->>'pts')::int,1)) from jsonb_array_elements(a.questions) x),
      'state', case when t.id is null then 'new' when t.status = 'started' and (a.mins is null or now() <= t.started_at + make_interval(mins => a.mins) + interval '2 minutes') then 'started'
                    when a.released_at is not null then 'released' else 'submitted' end);
  end if;
  return jsonb_build_object('id', a.id, 'title', a.title, 'lang', a.lang, 'kind', 'quiz', 'questions', pt_tq_strip(a.questions));
end $$;

create or replace function public.pt_tq_submit(p_assign bigint, p_answers jsonb, p_secs int)
returns jsonb language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); a tutor_quiz_assign; r jsonb; v_best int; t tutor_quiz_attempts; ans jsonb;
begin
  select * into a from tutor_quiz_assign where id = p_assign;
  if a.id is null or not pt_tq_can_take(a, me) then raise exception 'not_found'; end if;
  if jsonb_typeof(p_answers) <> 'array' then raise exception 'quiz_answers'; end if;
  if (select count(*) from tutor_quiz_attempts where user_id = me and created_at > now() - interval '1 hour') >= 40 then raise exception 'slow_down'; end if;
  -- 📋 test: one attempt; late hand-ins keep the last auto-saved answers
  if a.kind = 'test' then
    select * into t from tutor_quiz_attempts where assign_id = a.id and user_id = me;
    if t.id is null then raise exception 'test_not_started'; end if;
    if t.status = 'submitted' then raise exception 'test_done'; end if;
    ans := case when a.mins is not null and now() > t.started_at + make_interval(mins => a.mins) + interval '2 minutes' then t.answers else p_answers end;
    r := pt_tq_score(a.questions, ans);
    update tutor_quiz_attempts set status = 'submitted', answers = ans, details = r->'details', score = (r->>'score')::int, total = (r->>'total')::int,
           secs = least(greatest(extract(epoch from now() - t.started_at)::int,0), 86400), created_at = now() where id = t.id;
    return jsonb_build_object('sent', true, 'test', true);
  end if;
  -- live quiz on the board: one answer per person while it's open
  if pt_tq_live_open(a) then
    if exists (select 1 from tutor_quiz_attempts where assign_id = a.id and user_id = me) then raise exception 'quiz_done'; end if;
    r := pt_tq_score(a.questions, p_answers);
    insert into tutor_quiz_attempts(assign_id, user_id, answers, details, score, total, secs)
    values (a.id, me, p_answers, r->'details', (r->>'score')::int, (r->>'total')::int, least(greatest(coalesce(p_secs,0),0), 86400));
    return jsonb_build_object('sent', true);
  end if;
  r := pt_tq_score(a.questions, p_answers);
  insert into tutor_quiz_attempts(assign_id, user_id, answers, details, score, total, secs)
  values (a.id, me, p_answers, r->'details', (r->>'score')::int, (r->>'total')::int, least(greatest(coalesce(p_secs,0),0), 86400));
  select max(score * 100 / greatest(total,1)) into v_best from tutor_quiz_attempts where assign_id = a.id and user_id = me;
  return r || jsonb_build_object('questions', a.questions, 'answers', p_answers, 'best', v_best);
end $$;

-- ---------- student lists: tests show no score until released ----------
create or replace function public.pt_my_quizzes()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'title', a.title, 'lang', a.lang, 'n', jsonb_array_length(a.questions), 'due_at', a.due_at, 'created_at', a.created_at,
           'kind', a.kind, 'mins', a.mins, 'released', a.released_at is not null,
           'state', case when a.kind <> 'test' then null
                         when not exists (select 1 from tutor_quiz_attempts t where t.assign_id = a.id and t.user_id = auth.uid()) then 'new'
                         when a.released_at is not null and exists (select 1 from tutor_quiz_attempts t where t.assign_id = a.id and t.user_id = auth.uid() and t.status = 'submitted') then 'released'
                         when exists (select 1 from tutor_quiz_attempts t where t.assign_id = a.id and t.user_id = auth.uid() and t.status = 'started'
                                       and (a.mins is null or now() <= t.started_at + make_interval(mins => a.mins) + interval '2 minutes')) then 'started'
                         else 'submitted' end,
           'tutor', jsonb_build_object('name', (select display_name from profiles where id = a.tutor)),
           'tries', (select count(*) from tutor_quiz_attempts t where t.assign_id = a.id and t.user_id = auth.uid() and t.status = 'submitted'),
           'best', case when a.kind = 'test' and a.released_at is null then null
                        else (select max(t.score * 100 / greatest(t.total,1)) from tutor_quiz_attempts t where t.assign_id = a.id and t.user_id = auth.uid() and t.status = 'submitted') end,
           'last_at', (select max(t.created_at) from tutor_quiz_attempts t where t.assign_id = a.id and t.user_id = auth.uid() and t.status = 'submitted'))
         order by a.created_at desc), '[]'::jsonb)
    from tutor_quiz_assign a where pt_tq_can_take(a, auth.uid());
$$;

create or replace function public.pt_tq_my_attempts(p_assign bigint)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare a tutor_quiz_assign;
begin
  select * into a from tutor_quiz_assign where id = p_assign;
  if a.id is null or not pt_tq_can_take(a, auth.uid()) then raise exception 'not_found'; end if;
  if pt_tq_live_open(a) or (a.kind = 'test' and a.released_at is null) then return jsonb_build_object('attempts', '[]'::jsonb, 'waiting', true); end if;
  return jsonb_build_object('kind', a.kind, 'questions', a.questions, 'attempts', coalesce((select jsonb_agg(jsonb_build_object('score', t.score, 'total', t.total, 'secs', t.secs,
           'at', t.created_at, 'answers', t.answers, 'details', t.details, 'grades', t.grades, 'feedback', t.feedback) order by t.created_at)
           from tutor_quiz_attempts t where t.assign_id = a.id and t.user_id = auth.uid() and t.status = 'submitted'), '[]'));
end $$;

create or replace function public.pt_tq_review()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('assign', l.assign_id, 'title', a.title, 'q', q.x, 'given', l.answers -> (q.i::int - 1), 'at', l.created_at)
         order by l.created_at desc, q.i), '[]'::jsonb)
    from (select distinct on (assign_id) id, assign_id, answers, details, created_at from tutor_quiz_attempts
           where user_id = auth.uid() and status = 'submitted' order by assign_id, created_at desc, id desc) l
    join tutor_quiz_assign a on a.id = l.assign_id and pt_tq_can_take(a, auth.uid()) and not pt_tq_live_open(a) and (a.kind <> 'test' or a.released_at is not null)
    cross join lateral jsonb_array_elements(a.questions) with ordinality q(x, i)
   where q.x->>'t' <> 'write' and coalesce((l.details -> (q.i::int - 1) ->> 'ok')::boolean, false) = false;
$$;

-- tutor's quiz bank list: + time limit, + per assignment: kind, released, answers to grade
create or replace function public.pt_tq_mine()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'title', q.title, 'lang', q.lang, 'level', q.level, 'topic', q.topic, 'kind', q.kind, 'mins', q.mins,
           'questions', q.questions, 'n', jsonb_array_length(q.questions), 'updated_at', q.updated_at,
           'assigned', (select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'group_id', a.group_id, 'link_id', a.link_id, 'due_at', a.due_at, 'created_at', a.created_at,
                          'who', coalesce((select g.name from tutor_groups g where g.id = a.group_id), (select p.display_name from tutor_students s join profiles p on p.id = s.student where s.id = a.link_id), (select '📒 ' || b.title from lesson_boards b where b.id = a.board_id)), 'board_id', a.board_id, 'kind', a.kind, 'released_at', a.released_at,
                          'to_grade', (select count(*) from tutor_quiz_attempts t where t.assign_id = a.id and t.status = 'submitted' and t.graded_at is null and exists (select 1 from jsonb_array_elements(t.details) d where (d->>'pending')::boolean)),
                          'done', (select count(distinct t.user_id) from tutor_quiz_attempts t where t.assign_id = a.id),
                          'avg', (select round(avg(b.best)) from (select max(t.score * 100 / greatest(t.total,1)) best from tutor_quiz_attempts t where t.assign_id = a.id group by t.user_id) b))
                        order by a.created_at desc), '[]') from tutor_quiz_assign a where a.quiz_id = q.id and a.removed_at is null))
         order by q.updated_at desc), '[]'::jsonb)
    from tutor_quizzes q where q.tutor = auth.uid() and not q.archived;
$$;

-- ---------- tutor: grade + release ----------
create or replace function public.pt_tq_grade_list(p_assign bigint)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a tutor_quiz_assign;
begin
  select * into a from tutor_quiz_assign where id = p_assign and tutor = auth.uid();
  if a.id is null then raise exception 'not_found'; end if;
  perform pt_tq_finalize(a.id);
  return jsonb_build_object('id', a.id, 'title', a.title, 'kind', a.kind, 'mins', a.mins, 'released_at', a.released_at, 'questions', a.questions,
    'attempts', coalesce((select jsonb_agg(jsonb_build_object('id', t.id, 'name', p.display_name, 'avatar_url', p.avatar_url, 'status', t.status,
        'answers', t.answers, 'details', t.details, 'score', t.score, 'total', t.total, 'secs', t.secs, 'grades', t.grades, 'feedback', t.feedback,
        'graded', t.graded_at is not null or not exists (select 1 from jsonb_array_elements(t.details) d where (d->>'pending')::boolean),
        'at', t.created_at) order by p.display_name)
      from (select distinct on (user_id) * from tutor_quiz_attempts where assign_id = a.id order by user_id, created_at desc, id desc) t
      left join profiles p on p.id = t.user_id), '[]'::jsonb));
end $$;

create or replace function public.pt_tq_grade(p_attempt bigint, p_grades jsonb, p_feedback text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare t tutor_quiz_attempts; a tutor_quiz_assign; r jsonb; g jsonb;
begin
  select * into t from tutor_quiz_attempts where id = p_attempt;
  select * into a from tutor_quiz_assign where id = t.assign_id and tutor = auth.uid();
  if a.id is null then raise exception 'not_found'; end if;
  if t.status <> 'submitted' then raise exception 'test_not_done'; end if;
  -- only written questions take manual points
  select coalesce(jsonb_object_agg(k, v), '{}'::jsonb) into g from jsonb_each(coalesce(p_grades,'{}'::jsonb)) e(k, v)
   where k ~ '^\d+$' and (a.questions -> k::int ->> 't') = 'write' and jsonb_typeof(v) = 'number';
  r := pt_tq_score(a.questions, t.answers, g);
  update tutor_quiz_attempts set grades = g, feedback = nullif(left(trim(coalesce(p_feedback,'')),1000),''), graded_at = now(),
         details = r->'details', score = (r->>'score')::int, total = (r->>'total')::int where id = t.id;
  return jsonb_build_object('score', r->'score', 'total', r->'total');
end $$;

create or replace function public.pt_tq_release(p_assign bigint)
returns int language plpgsql security definer set search_path = public as $$
declare a tutor_quiz_assign; u uuid; n int := 0;
begin
  select * into a from tutor_quiz_assign where id = p_assign and tutor = auth.uid();
  if a.id is null then raise exception 'not_found'; end if;
  perform pt_tq_finalize(a.id);
  update tutor_quiz_assign set released_at = coalesce(released_at, now()) where id = a.id;
  for u in select distinct user_id from tutor_quiz_attempts where assign_id = a.id and status = 'submitted' loop
    continue when pt_blocked_between(a.tutor, u);
    perform pt_notify(u, 'test_result', null, 'test_result:' || a.id::text || ':' || u::text, jsonb_build_object('from_user', a.tutor, 'assign', a.id, 'title', a.title));
    n := n + 1;
  end loop;
  return n;
end $$;

revoke execute on function public.pt_tq_deadline(public.tutor_quiz_assign, public.tutor_quiz_attempts), public.pt_tq_finalize(bigint),
  public.pt_tq_score(jsonb,jsonb,jsonb) from anon, authenticated, public;
drop function if exists public.pt_tq_score(jsonb, jsonb);
grant execute on function public.pt_tq_save(bigint,text,text,text,text,jsonb,text,int), public.pt_tq_test_start(bigint), public.pt_tq_test_save(bigint,jsonb),
  public.pt_tq_grade_list(bigint), public.pt_tq_grade(bigint,jsonb,text), public.pt_tq_release(bigint) to authenticated;
revoke execute on function public.pt_tq_save(bigint,text,text,text,text,jsonb,text,int), public.pt_tq_test_start(bigint), public.pt_tq_test_save(bigint,jsonb),
  public.pt_tq_grade_list(bigint), public.pt_tq_grade(bigint,jsonb,text), public.pt_tq_release(bigint) from anon, public;
notify pgrst, 'reload schema';
