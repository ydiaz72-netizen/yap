-- =====================================================================
-- PonteTalk · 📝 Quiz bank step 2: live quiz on the Lesson Board
-- Run once in Supabase → SQL Editor, AFTER tutor_quiz.sql and lesson_board.sql. Safe to run again.
--
-- On a LIVE board the tutor picks a quiz from her bank (optional 1–10 min timer).
-- Everyone in the lesson answers once on their phone. Nobody sees answers or scores until the tutor taps
-- "Show results": then the board shows the class average, % right per question and the perfect scores;
-- each student sees their own score. Afterwards the quiz stays in everyone's quiz history and can be retried
-- as practice (best score counts), exactly like an assigned quiz.
-- =====================================================================

alter table public.tutor_quiz_assign add column if not exists board_id bigint references public.lesson_boards(id) on delete cascade;
alter table public.tutor_quiz_assign add column if not exists live text check (live is null or live in ('open','closed'));
alter table public.tutor_quiz_assign add column if not exists closes_at timestamptz;
alter table public.tutor_quiz_assign add column if not exists closed_at timestamptz;
create index if not exists tutor_quiz_assign_board on public.tutor_quiz_assign (board_id);
do $$ declare c text; begin
  for c in select conname from pg_constraint where conrelid = 'public.tutor_quiz_assign'::regclass and contype = 'c' and pg_get_constraintdef(oid) like '%group_id%link_id%' loop
    execute format('alter table public.tutor_quiz_assign drop constraint %I', c);
  end loop;
end $$;
alter table public.tutor_quiz_assign add constraint tutor_quiz_assign_target check (num_nonnulls(group_id, link_id, board_id) = 1);

create or replace function public.pt_tq_live_open(a public.tutor_quiz_assign)
returns boolean language sql stable as $$
  select coalesce(a.live = 'open' and (a.closes_at is null or a.closes_at > now()), false);
$$;

create or replace function public.pt_tq_can_take(a public.tutor_quiz_assign, u uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select a.removed_at is null and not pt_blocked_between(a.tutor, u) and (exists (
    select 1 from tutor_students s where s.tutor = a.tutor and s.student = u and s.status = 'active' and s.consent_at is not null
       and ((a.link_id is not null and s.id = a.link_id) or (a.group_id is not null and s.group_id = a.group_id)))
    or (a.board_id is not null and u <> a.tutor and exists (select 1 from lesson_boards b where b.id = a.board_id and u in (select pt_board_people(b)))));
$$;

create or replace function public.pt_tq_submit(p_assign bigint, p_answers jsonb, p_secs int)
returns jsonb language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); a tutor_quiz_assign; r jsonb; v_best int;
begin
  select * into a from tutor_quiz_assign where id = p_assign;
  if a.id is null or not pt_tq_can_take(a, me) then raise exception 'not_found'; end if;
  if jsonb_typeof(p_answers) <> 'array' then raise exception 'quiz_answers'; end if;
  if (select count(*) from tutor_quiz_attempts where user_id = me and created_at > now() - interval '1 hour') >= 40 then raise exception 'slow_down'; end if;
  -- live quiz on the board: one answer per person while it's open, results only when the tutor reveals them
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
  -- after submitting, the student sees the right answers + explanations
  return r || jsonb_build_object('questions', a.questions, 'answers', p_answers, 'best', v_best);
end $$;

create or replace function public.pt_tq_mine()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'title', q.title, 'lang', q.lang, 'level', q.level, 'topic', q.topic, 'kind', q.kind,
           'questions', q.questions, 'n', jsonb_array_length(q.questions), 'updated_at', q.updated_at,
           'assigned', (select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'group_id', a.group_id, 'link_id', a.link_id, 'due_at', a.due_at, 'created_at', a.created_at,
                          'who', coalesce((select g.name from tutor_groups g where g.id = a.group_id), (select p.display_name from tutor_students s join profiles p on p.id = s.student where s.id = a.link_id), (select '📒 ' || b.title from lesson_boards b where b.id = a.board_id)), 'board_id', a.board_id,
                          'done', (select count(distinct t.user_id) from tutor_quiz_attempts t where t.assign_id = a.id),
                          'avg', (select round(avg(b.best)) from (select max(t.score * 100 / greatest(t.total,1)) best from tutor_quiz_attempts t where t.assign_id = a.id group by t.user_id) b))
                        order by a.created_at desc), '[]') from tutor_quiz_assign a where a.quiz_id = q.id and a.removed_at is null))
         order by q.updated_at desc), '[]'::jsonb)
    from tutor_quizzes q where q.tutor = auth.uid() and not q.archived;
$$;

create or replace function public.pt_tq_results(p_assign bigint)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare a tutor_quiz_assign;
begin
  select * into a from tutor_quiz_assign where id = p_assign and tutor = auth.uid();
  if a.id is null then raise exception 'not_found'; end if;
  return jsonb_build_object('id', a.id, 'title', a.title, 'questions', a.questions, 'due_at', a.due_at,
    'students', coalesce((select jsonb_agg(x order by (x->>'best') is null, (x->>'best')::int desc nulls last, x->>'name') from (
        select jsonb_build_object('user_id', s.student, 'link_id', s.link_id, 'name', p.display_name, 'avatar_url', p.avatar_url,
          'tries', (select count(*) from tutor_quiz_attempts t where t.assign_id = a.id and t.user_id = s.student),
          'best', (select max(t.score * 100 / greatest(t.total,1)) from tutor_quiz_attempts t where t.assign_id = a.id and t.user_id = s.student),
          'secs', (select t.secs from tutor_quiz_attempts t where t.assign_id = a.id and t.user_id = s.student order by t.score desc, t.created_at limit 1),
          'last_at', (select max(t.created_at) from tutor_quiz_attempts t where t.assign_id = a.id and t.user_id = s.student)) x
          from (select st.student, st.id link_id from tutor_students st where st.tutor = a.tutor and st.status = 'active' and st.consent_at is not null
                   and ((a.link_id is not null and st.id = a.link_id) or (a.group_id is not null and st.group_id = a.group_id))
                union
                select u, null from lesson_boards b, lateral pt_board_people(b) u where b.id = a.board_id and u <> a.tutor) s join profiles p on p.id = s.student) y), '[]'::jsonb),
    -- per question: share of students whose LATEST attempt got it wrong
    'missed', coalesce((select jsonb_agg(coalesce(m.miss,0) order by g.i) from generate_series(0, jsonb_array_length(a.questions)-1) g(i)
        left join (select i2 - 1 i, round(100.0 * count(*) filter (where not (d->>'ok')::boolean) / count(*)) miss
                     from (select distinct on (user_id) details from tutor_quiz_attempts where assign_id = a.id order by user_id, created_at desc, id desc) l,
                          jsonb_array_elements(l.details) with ordinality e(d, i2) group by i2) m on m.i = g.i), '[]'::jsonb));
end $$;

create or replace function public.pt_tq_student(p_link bigint)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('assign', a.id, 'title', a.title, 'created_at', a.created_at,
           'tries', (select count(*) from tutor_quiz_attempts t where t.assign_id = a.id and t.user_id = s.student),
           'best', (select max(t.score * 100 / greatest(t.total,1)) from tutor_quiz_attempts t where t.assign_id = a.id and t.user_id = s.student),
           'last_at', (select max(t.created_at) from tutor_quiz_attempts t where t.assign_id = a.id and t.user_id = s.student))
         order by a.created_at desc), '[]'::jsonb)
    from tutor_students s join tutor_quiz_assign a on a.tutor = s.tutor and ((a.link_id = s.id) or (a.group_id is not null and a.group_id = s.group_id)
           or (a.board_id is not null and exists (select 1 from tutor_quiz_attempts t where t.assign_id = a.id and t.user_id = s.student)))
   where s.id = p_link and s.tutor = auth.uid() and a.removed_at is null;
$$;

-- history + review: hide answers while a live quiz is still open
create or replace function public.pt_tq_my_attempts(p_assign bigint)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare a tutor_quiz_assign;
begin
  select * into a from tutor_quiz_assign where id = p_assign;
  if a.id is null or not pt_tq_can_take(a, auth.uid()) then raise exception 'not_found'; end if;
  if not exists (select 1 from tutor_quiz_attempts where assign_id = a.id and user_id = auth.uid()) then return jsonb_build_object('attempts', '[]'::jsonb); end if;
  -- live quiz still open: no answers yet
  if pt_tq_live_open(a) then return jsonb_build_object('attempts', '[]'::jsonb, 'waiting', true); end if;
  return jsonb_build_object('questions', a.questions, 'attempts', coalesce((select jsonb_agg(jsonb_build_object('score', t.score, 'total', t.total, 'secs', t.secs,
           'at', t.created_at, 'answers', t.answers, 'details', t.details) order by t.created_at) from tutor_quiz_attempts t where t.assign_id = a.id and t.user_id = auth.uid()), '[]'));
end $$;

create or replace function public.pt_tq_review()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('assign', l.assign_id, 'title', a.title, 'q', q.x, 'given', l.answers -> (q.i::int - 1), 'at', l.created_at)
         order by l.created_at desc, q.i), '[]'::jsonb)
    from (select distinct on (assign_id) id, assign_id, answers, details, created_at from tutor_quiz_attempts where user_id = auth.uid() order by assign_id, created_at desc, id desc) l
    join tutor_quiz_assign a on a.id = l.assign_id and pt_tq_can_take(a, auth.uid()) and not pt_tq_live_open(a)
    cross join lateral jsonb_array_elements(a.questions) with ordinality q(x, i)
   where not coalesce((l.details -> (q.i::int - 1) ->> 'ok')::boolean, false);
$$;

-- tutor: start a live quiz on a live board
create or replace function public.pt_tq_live_start(p_board bigint, p_quiz bigint, p_mins int)
returns bigint language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); b lesson_boards; q tutor_quizzes; v_id bigint;
begin
  select * into b from lesson_boards where id = p_board and tutor = me;
  if b.id is null then raise exception 'not_found'; end if;
  if b.status <> 'live' then raise exception 'board_closed'; end if;
  select * into q from tutor_quizzes where id = p_quiz and tutor = me and not archived;
  if q.id is null then raise exception 'not_found'; end if;
  if exists (select 1 from tutor_quiz_assign a where a.board_id = b.id and a.removed_at is null and pt_tq_live_open(a)) then raise exception 'quiz_open'; end if;
  insert into tutor_quiz_assign(quiz_id, tutor, board_id, title, lang, questions, live, closes_at)
  values (q.id, me, b.id, q.title, q.lang, q.questions, 'open',
          case when coalesce(p_mins,0) > 0 then now() + make_interval(mins => least(p_mins,10)) end) returning id into v_id;
  return v_id;
end $$;

-- tutor: show the results (closes answering)
create or replace function public.pt_tq_live_close(p_assign bigint)
returns void language sql security definer set search_path = public as $$
  update tutor_quiz_assign set live = 'closed', closed_at = coalesce(closed_at, now()), closes_at = least(coalesce(closes_at, now()), now())
   where id = p_assign and tutor = auth.uid() and live is not null;
$$;

-- everyone on the board: live quizzes (first answer during the live quiz counts here)
create or replace function public.pt_tq_live_list(p_board bigint)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid(); b lesson_boards; is_tutor boolean;
begin
  select * into b from lesson_boards where id = p_board;
  if b.id is null or not pt_board_can_see(b.id, me) then return '[]'::jsonb; end if;
  is_tutor := b.tutor = me;
  return coalesce((select jsonb_agg(x.j order by x.at) from (
    select a.created_at at, jsonb_build_object('id', a.id, 'at', a.created_at, 'title', a.title, 'n', jsonb_array_length(a.questions),
      'open', pt_tq_live_open(a), 'shown', a.live = 'closed',
      'left', case when a.closes_at is not null and pt_tq_live_open(a) then greatest(0, ceil(extract(epoch from a.closes_at - now())))::int end,
      'answered', (select count(distinct t.user_id) from tutor_quiz_attempts t where t.assign_id = a.id and t.created_at <= coalesce(a.closed_at, a.closes_at, now())),
      'people', (select count(*) from pt_board_people(b) u where u <> b.tutor),
      'my_done', exists (select 1 from tutor_quiz_attempts t where t.assign_id = a.id and t.user_id = me),
      'mine', case when a.live = 'closed' then (select jsonb_build_object('score', f.score, 'total', f.total) from tutor_quiz_attempts f
                     where f.assign_id = a.id and f.user_id = me order by f.created_at, f.id limit 1) end,
      'results', case when a.live = 'closed' then (
          with first as (select distinct on (t.user_id) t.user_id, t.score, t.total, t.details from tutor_quiz_attempts t
                          where t.assign_id = a.id and t.created_at <= coalesce(a.closed_at, now()) order by t.user_id, t.created_at, t.id)
          select jsonb_build_object(
            'avg', (select round(avg(score * 100.0 / greatest(total,1))) from first),
            'perfect', (select count(*) from first where score = total),
            'right', coalesce((select jsonb_agg(coalesce(r.pct,0) order by g.i) from generate_series(1, jsonb_array_length(a.questions)) g(i)
                       left join (select i2, round(100.0 * count(*) filter (where (d->>'ok')::boolean) / count(*)) pct
                                    from first, jsonb_array_elements(first.details) with ordinality e(d, i2) group by i2) r on r.i2 = g.i), '[]'::jsonb),
            'questions', a.questions,
            'students', case when is_tutor then coalesce((select jsonb_agg(jsonb_build_object('name', split_part(coalesce(p.display_name,'?'),' ',1), 'score', f.score, 'total', f.total)
                          order by f.score desc, p.display_name) from first f left join profiles p on p.id = f.user_id), '[]'::jsonb) end)) end
    ) j from tutor_quiz_assign a where a.board_id = b.id and a.removed_at is null) x), '[]'::jsonb);
end $$;

revoke execute on function public.pt_tq_live_open(public.tutor_quiz_assign) from anon, authenticated, public;
grant execute on function public.pt_tq_live_start(bigint,bigint,int), public.pt_tq_live_close(bigint), public.pt_tq_live_list(bigint) to authenticated;
revoke execute on function public.pt_tq_live_start(bigint,bigint,int), public.pt_tq_live_close(bigint), public.pt_tq_live_list(bigint) from anon, public;
notify pgrst, 'reload schema';
