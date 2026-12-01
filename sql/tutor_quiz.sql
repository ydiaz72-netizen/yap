-- =====================================================================
-- PonteTalk · 🎓 Tutor Studio: 📝 Quiz bank (step 1: bank + assign to a group or a student + history)
-- Run once in Supabase → SQL Editor, AFTER tutor_groups.sql and tutor_assign.sql. Safe to run again.
--
-- Tutors write quizzes once and reuse them. Question types:
--   mc  multiple choice   { "t":"mc",  "q":"…", "o":["a","b","c"], "a":1, "why":"…" }
--   tf  true / false      { "t":"tf",  "q":"…", "a":true, "why":"…" }
--   gap fill in the gap   { "t":"gap", "q":"Ich ___ nach Hause gegangen.", "a":["bin"], "why":"…" }
-- Gap answers ignore capitals, extra spaces and end punctuation. A missing accent/umlaut still counts,
-- but the student is told ("watch the spelling: schön").
-- Assigning copies the questions, so later edits never change old results.
-- Scores are worked out here on the server; students never get the right answers before they submit.
-- Retakes: every attempt is kept, the BEST score counts.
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
               'tutor_invite','tutor_request','tutor_yes','tutor_task','tutor_nudge','tutor_post','tutor_apply','tutor_decided','board_new','battle_new','board_live','quiz_new']
      || coalesce((select array_agg(distinct kind) from public.notifications where kind is not null), '{}')) k where k <> '') into ks;
  alter table public.notifications drop constraint if exists notifications_kind_check;
  execute format('alter table public.notifications add constraint notifications_kind_check check (kind = any (%L::text[]))', ks);
end $$;

create table if not exists public.tutor_quizzes (
  id         bigserial primary key,
  tutor      uuid not null references auth.users(id) on delete cascade,
  title      text not null check (char_length(title) between 1 and 80),
  lang       text check (lang is null or char_length(lang) <= 8),
  level      text check (level is null or level in ('A1','A2','B1','B2','C1','C2')),
  topic      text check (topic is null or char_length(topic) <= 60),
  kind       text not null default 'quiz' check (kind in ('quiz','test')),
  questions  jsonb not null default '[]',
  archived   boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists tutor_quizzes_tutor on public.tutor_quizzes (tutor, updated_at desc);

create table if not exists public.tutor_quiz_assign (
  id         bigserial primary key,
  quiz_id    bigint not null references public.tutor_quizzes(id) on delete cascade,
  tutor      uuid not null references auth.users(id) on delete cascade,
  group_id   bigint references public.tutor_groups(id) on delete cascade,
  link_id    bigint references public.tutor_students(id) on delete cascade,
  title      text not null,
  lang       text,
  questions  jsonb not null,           -- copy at the moment of assigning
  due_at     timestamptz,
  created_at timestamptz not null default now(),
  removed_at timestamptz,
  check ((group_id is null) <> (link_id is null))
);
create index if not exists tutor_quiz_assign_quiz on public.tutor_quiz_assign (quiz_id);
create index if not exists tutor_quiz_assign_group on public.tutor_quiz_assign (group_id);
create index if not exists tutor_quiz_assign_link on public.tutor_quiz_assign (link_id);

create table if not exists public.tutor_quiz_attempts (
  id         bigserial primary key,
  assign_id  bigint not null references public.tutor_quiz_assign(id) on delete cascade,
  user_id    uuid not null references auth.users(id) on delete cascade,
  answers    jsonb not null,
  details    jsonb not null,           -- [{ "ok":true, "near":false }]
  score      int not null,
  total      int not null,
  secs       int,
  created_at timestamptz not null default now()
);
create index if not exists tutor_quiz_attempts_a on public.tutor_quiz_attempts (assign_id, user_id, created_at);
alter table public.tutor_quizzes enable row level security;
alter table public.tutor_quiz_assign enable row level security;
alter table public.tutor_quiz_attempts enable row level security;
revoke all on public.tutor_quizzes, public.tutor_quiz_assign, public.tutor_quiz_attempts from anon, authenticated;

-- ---------- helpers ----------
-- clean + check the questions a tutor sends (max 50)
create or replace function public.pt_tq_clean(p jsonb)
returns jsonb language plpgsql immutable set search_path = public as $$
declare out jsonb := '[]'; x jsonb; t text; o jsonb; a jsonb; n int;
begin
  if jsonb_typeof(p) <> 'array' then raise exception 'quiz_questions'; end if;
  for x in select v from jsonb_array_elements(p) v limit 50 loop
    t := x->>'t';
    if nullif(trim(coalesce(x->>'q','')),'') is null then continue; end if;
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
    else continue;
    end if;
    out := out || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('t', t, 'q', left(trim(x->>'q'),300), 'o', o, 'a', a,
             'why', nullif(left(trim(coalesce(x->>'why','')),300),''))));
  end loop;
  if jsonb_array_length(out) = 0 then raise exception 'quiz_empty'; end if;
  return out;
end $$;

-- the questions without answers (what students see before submitting)
create or replace function public.pt_tq_strip(p jsonb)
returns jsonb language sql immutable as $$
  select coalesce(jsonb_agg((x - 'a' - 'why') order by i), '[]') from jsonb_array_elements(p) with ordinality e(x,i);
$$;

-- typed-answer compare: ignore capitals, spaces, end punctuation; "near" = same letters without accents/umlauts
create or replace function public.pt_tq_norm(s text, strip boolean)
returns text language sql immutable as $$
  select case when strip then translate(v, 'áàâäãåéèêëíìîïóòôöõúùûüñçßÁÀÂÄÃÉÈÊËÍÌÎÏÓÒÔÖÕÚÙÛÜÑÇ', 'aaaaaaeeeeiiiiooooouuuuncsaaaaaeeeeiiiiooooouuuunc') else v end
    from (select regexp_replace(regexp_replace(lower(trim(coalesce(s,''))), '\s+', ' ', 'g'), '[.!?,;:]+$', '') v) q;
$$;

create or replace function public.pt_tq_score(p_q jsonb, p_ans jsonb)
returns jsonb language plpgsql immutable set search_path = public as $$
declare det jsonb := '[]'; x jsonb; i int := 0; g jsonb; ok boolean; near boolean; sc int := 0;
begin
  for x in select v from jsonb_array_elements(p_q) v loop
    g := coalesce(p_ans -> i, 'null'); ok := false; near := false;
    if x->>'t' = 'mc' then ok := jsonb_typeof(g) = 'number' and g::text::int = (x->>'a')::int;
    elsif x->>'t' = 'tf' then ok := jsonb_typeof(g) = 'boolean' and g = x->'a';
    elsif x->>'t' = 'gap' and jsonb_typeof(g) = 'string' then
      ok := exists (select 1 from jsonb_array_elements_text(x->'a') r where pt_tq_norm(r,false) = pt_tq_norm(g #>> '{}', false));
      if not ok then near := exists (select 1 from jsonb_array_elements_text(x->'a') r where pt_tq_norm(r,true) = pt_tq_norm(g #>> '{}', true) and pt_tq_norm(r,true) <> ''); ok := near; end if;
    end if;
    if ok then sc := sc + 1; end if;
    det := det || jsonb_build_array(jsonb_build_object('ok', ok, 'near', near));
    i := i + 1;
  end loop;
  return jsonb_build_object('score', sc, 'total', i, 'details', det);
end $$;

-- can this person take this assignment?
create or replace function public.pt_tq_can_take(a public.tutor_quiz_assign, u uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select a.removed_at is null and not pt_blocked_between(a.tutor, u) and exists (
    select 1 from tutor_students s where s.tutor = a.tutor and s.student = u and s.status = 'active' and s.consent_at is not null
       and ((a.link_id is not null and s.id = a.link_id) or (a.group_id is not null and s.group_id = a.group_id)));
$$;

-- ---------- tutor ----------
create or replace function public.pt_tq_save(p_id bigint, p_title text, p_lang text, p_level text, p_topic text, p_questions jsonb)
returns bigint language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); q jsonb; v_id bigint;
begin
  if me is null then raise exception 'sign_in_required'; end if;
  if not exists (select 1 from profiles where id = me and tutor_on) then raise exception 'tutor_off'; end if;
  q := pt_tq_clean(p_questions);
  if nullif(trim(coalesce(p_title,'')),'') is null then raise exception 'quiz_title'; end if;
  if p_id is null then
    if (select count(*) from tutor_quizzes where tutor = me and not archived) >= 300 then raise exception 'slow_down'; end if;
    insert into tutor_quizzes(tutor, title, lang, level, topic, questions)
    values (me, left(trim(p_title),80), nullif(left(p_lang,8),''), nullif(p_level,''), nullif(left(trim(coalesce(p_topic,'')),60),''), q) returning id into v_id;
  else
    update tutor_quizzes set title = left(trim(p_title),80), lang = nullif(left(p_lang,8),''), level = nullif(p_level,''),
           topic = nullif(left(trim(coalesce(p_topic,'')),60),''), questions = q, updated_at = now()
     where id = p_id and tutor = me and not archived returning id into v_id;
    if v_id is null then raise exception 'not_found'; end if;
  end if;
  return v_id;
end $$;

create or replace function public.pt_tq_archive(p_id bigint)
returns void language sql security definer set search_path = public as $$
  update tutor_quizzes set archived = true, updated_at = now() where id = p_id and tutor = auth.uid();
$$;

create or replace function public.pt_tq_mine()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'title', q.title, 'lang', q.lang, 'level', q.level, 'topic', q.topic, 'kind', q.kind,
           'questions', q.questions, 'n', jsonb_array_length(q.questions), 'updated_at', q.updated_at,
           'assigned', (select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'group_id', a.group_id, 'link_id', a.link_id, 'due_at', a.due_at, 'created_at', a.created_at,
                          'who', coalesce((select g.name from tutor_groups g where g.id = a.group_id), (select p.display_name from tutor_students s join profiles p on p.id = s.student where s.id = a.link_id)),
                          'done', (select count(distinct t.user_id) from tutor_quiz_attempts t where t.assign_id = a.id),
                          'avg', (select round(avg(b.best)) from (select max(t.score * 100 / greatest(t.total,1)) best from tutor_quiz_attempts t where t.assign_id = a.id group by t.user_id) b))
                        order by a.created_at desc), '[]') from tutor_quiz_assign a where a.quiz_id = q.id and a.removed_at is null))
         order by q.updated_at desc), '[]'::jsonb)
    from tutor_quizzes q where q.tutor = auth.uid() and not q.archived;
$$;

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
  insert into tutor_quiz_assign(quiz_id, tutor, group_id, link_id, title, lang, questions, due_at)
  values (q.id, me, p_group, p_link, q.title, q.lang, q.questions, case when p_due > now() then p_due end) returning id into v_id;
  for u in select s.student from tutor_students s where s.tutor = me and s.status = 'active' and s.consent_at is not null
            and ((p_link is not null and s.id = p_link) or (p_group is not null and s.group_id = p_group)) loop
    continue when pt_blocked_between(me, u);
    perform pt_notify(u, 'quiz_new', null, 'quiz_new:' || v_id::text || ':' || u::text, jsonb_build_object('from_user', me, 'assign', v_id, 'title', q.title));
  end loop;
  return v_id;
end $$;

create or replace function public.pt_tq_unassign(p_id bigint)
returns void language sql security definer set search_path = public as $$
  update tutor_quiz_assign set removed_at = now() where id = p_id and tutor = auth.uid() and removed_at is null;
$$;

-- results of one assignment: each student's best, attempts, time; how often each question was missed
create or replace function public.pt_tq_results(p_assign bigint)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare a tutor_quiz_assign;
begin
  select * into a from tutor_quiz_assign where id = p_assign and tutor = auth.uid();
  if a.id is null then raise exception 'not_found'; end if;
  return jsonb_build_object('id', a.id, 'title', a.title, 'questions', a.questions, 'due_at', a.due_at,
    'students', coalesce((select jsonb_agg(x order by (x->>'best') is null, (x->>'best')::int desc nulls last, x->>'name') from (
        select jsonb_build_object('user_id', s.student, 'link_id', s.id, 'name', p.display_name, 'avatar_url', p.avatar_url,
          'tries', (select count(*) from tutor_quiz_attempts t where t.assign_id = a.id and t.user_id = s.student),
          'best', (select max(t.score * 100 / greatest(t.total,1)) from tutor_quiz_attempts t where t.assign_id = a.id and t.user_id = s.student),
          'secs', (select t.secs from tutor_quiz_attempts t where t.assign_id = a.id and t.user_id = s.student order by t.score desc, t.created_at limit 1),
          'last_at', (select max(t.created_at) from tutor_quiz_attempts t where t.assign_id = a.id and t.user_id = s.student)) x
          from tutor_students s join profiles p on p.id = s.student
         where s.tutor = a.tutor and s.status = 'active' and s.consent_at is not null
           and ((a.link_id is not null and s.id = a.link_id) or (a.group_id is not null and s.group_id = a.group_id))) y), '[]'::jsonb),
    -- per question: share of students whose LATEST attempt got it wrong
    'missed', coalesce((select jsonb_agg(coalesce(m.miss,0) order by g.i) from generate_series(0, jsonb_array_length(a.questions)-1) g(i)
        left join (select i2 - 1 i, round(100.0 * count(*) filter (where not (d->>'ok')::boolean) / count(*)) miss
                     from (select distinct on (user_id) details from tutor_quiz_attempts where assign_id = a.id order by user_id, created_at desc, id desc) l,
                          jsonb_array_elements(l.details) with ordinality e(d, i2) group by i2) m on m.i = g.i), '[]'::jsonb));
end $$;

-- one student's quiz history (for the tutor's student page)
create or replace function public.pt_tq_student(p_link bigint)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('assign', a.id, 'title', a.title, 'created_at', a.created_at,
           'tries', (select count(*) from tutor_quiz_attempts t where t.assign_id = a.id and t.user_id = s.student),
           'best', (select max(t.score * 100 / greatest(t.total,1)) from tutor_quiz_attempts t where t.assign_id = a.id and t.user_id = s.student),
           'last_at', (select max(t.created_at) from tutor_quiz_attempts t where t.assign_id = a.id and t.user_id = s.student))
         order by a.created_at desc), '[]'::jsonb)
    from tutor_students s join tutor_quiz_assign a on a.tutor = s.tutor and ((a.link_id = s.id) or (a.group_id is not null and a.group_id = s.group_id))
   where s.id = p_link and s.tutor = auth.uid() and a.removed_at is null;
$$;

-- ---------- student ----------
create or replace function public.pt_my_quizzes()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'title', a.title, 'lang', a.lang, 'n', jsonb_array_length(a.questions), 'due_at', a.due_at, 'created_at', a.created_at,
           'tutor', jsonb_build_object('name', (select display_name from profiles where id = a.tutor)),
           'tries', (select count(*) from tutor_quiz_attempts t where t.assign_id = a.id and t.user_id = auth.uid()),
           'best', (select max(t.score * 100 / greatest(t.total,1)) from tutor_quiz_attempts t where t.assign_id = a.id and t.user_id = auth.uid()),
           'last_at', (select max(t.created_at) from tutor_quiz_attempts t where t.assign_id = a.id and t.user_id = auth.uid()))
         order by a.created_at desc), '[]'::jsonb)
    from tutor_quiz_assign a where pt_tq_can_take(a, auth.uid());
$$;

create or replace function public.pt_tq_take(p_assign bigint)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare a tutor_quiz_assign;
begin
  select * into a from tutor_quiz_assign where id = p_assign;
  if a.id is null or not pt_tq_can_take(a, auth.uid()) then raise exception 'not_found'; end if;
  return jsonb_build_object('id', a.id, 'title', a.title, 'lang', a.lang, 'questions', pt_tq_strip(a.questions));
end $$;

create or replace function public.pt_tq_submit(p_assign bigint, p_answers jsonb, p_secs int)
returns jsonb language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); a tutor_quiz_assign; r jsonb; v_best int;
begin
  select * into a from tutor_quiz_assign where id = p_assign;
  if a.id is null or not pt_tq_can_take(a, me) then raise exception 'not_found'; end if;
  if jsonb_typeof(p_answers) <> 'array' then raise exception 'quiz_answers'; end if;
  if (select count(*) from tutor_quiz_attempts where user_id = me and created_at > now() - interval '1 hour') >= 40 then raise exception 'slow_down'; end if;
  r := pt_tq_score(a.questions, p_answers);
  insert into tutor_quiz_attempts(assign_id, user_id, answers, details, score, total, secs)
  values (a.id, me, p_answers, r->'details', (r->>'score')::int, (r->>'total')::int, least(greatest(coalesce(p_secs,0),0), 86400));
  select max(score * 100 / greatest(total,1)) into v_best from tutor_quiz_attempts where assign_id = a.id and user_id = me;
  -- after submitting, the student sees the right answers + explanations
  return r || jsonb_build_object('questions', a.questions, 'answers', p_answers, 'best', v_best);
end $$;

-- my attempts on one assignment (history) — with the right answers, since they already submitted
create or replace function public.pt_tq_my_attempts(p_assign bigint)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare a tutor_quiz_assign;
begin
  select * into a from tutor_quiz_assign where id = p_assign;
  if a.id is null or not pt_tq_can_take(a, auth.uid()) then raise exception 'not_found'; end if;
  if not exists (select 1 from tutor_quiz_attempts where assign_id = a.id and user_id = auth.uid()) then return jsonb_build_object('attempts', '[]'::jsonb); end if;
  return jsonb_build_object('questions', a.questions, 'attempts', coalesce((select jsonb_agg(jsonb_build_object('score', t.score, 'total', t.total, 'secs', t.secs,
           'at', t.created_at, 'answers', t.answers, 'details', t.details) order by t.created_at) from tutor_quiz_attempts t where t.assign_id = a.id and t.user_id = auth.uid()), '[]'));
end $$;

-- 🔁 to review: questions I got wrong on my latest attempt of each quiz (goes in My Desk › From my tutor)
create or replace function public.pt_tq_review()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('assign', l.assign_id, 'title', a.title, 'q', q.x, 'given', l.answers -> (q.i::int - 1), 'at', l.created_at)
         order by l.created_at desc, q.i), '[]'::jsonb)
    from (select distinct on (assign_id) id, assign_id, answers, details, created_at from tutor_quiz_attempts where user_id = auth.uid() order by assign_id, created_at desc, id desc) l
    join tutor_quiz_assign a on a.id = l.assign_id and pt_tq_can_take(a, auth.uid())
    cross join lateral jsonb_array_elements(a.questions) with ordinality q(x, i)
   where not coalesce((l.details -> (q.i::int - 1) ->> 'ok')::boolean, false);
$$;

revoke execute on function public.pt_tq_clean(jsonb), public.pt_tq_strip(jsonb), public.pt_tq_norm(text,boolean), public.pt_tq_score(jsonb,jsonb),
  public.pt_tq_can_take(public.tutor_quiz_assign, uuid) from anon, authenticated, public;
grant execute on function public.pt_tq_save(bigint,text,text,text,text,jsonb), public.pt_tq_archive(bigint), public.pt_tq_mine(),
  public.pt_tq_assign(bigint,bigint,bigint,timestamptz), public.pt_tq_unassign(bigint), public.pt_tq_results(bigint), public.pt_tq_student(bigint),
  public.pt_my_quizzes(), public.pt_tq_take(bigint), public.pt_tq_submit(bigint,jsonb,int), public.pt_tq_my_attempts(bigint), public.pt_tq_review() to authenticated;
revoke execute on function public.pt_tq_save(bigint,text,text,text,text,jsonb), public.pt_tq_archive(bigint), public.pt_tq_mine(),
  public.pt_tq_assign(bigint,bigint,bigint,timestamptz), public.pt_tq_unassign(bigint), public.pt_tq_results(bigint), public.pt_tq_student(bigint),
  public.pt_my_quizzes(), public.pt_tq_take(bigint), public.pt_tq_submit(bigint,jsonb,int), public.pt_tq_my_attempts(bigint), public.pt_tq_review() from anon, public;
notify pgrst, 'reload schema';
