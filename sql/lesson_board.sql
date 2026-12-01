-- =====================================================================
-- PonteTalk · 📒 Lesson Board, step 1: live board + student Notebook
-- Run once in Supabase → SQL Editor, AFTER the tutor_*.sql files and my_words.sql. Safe to run again.
--
-- A tutor opens a board for a lesson: one of their sessions, one group, or one student.
-- They add blocks while teaching: 📚 new words · ✏️ corrections · 📐 grammar tips · 💬 phrases · 🎯 next time · 📝 note.
-- Everyone in that lesson sees the board LIVE (sessions: people who joined; group / student: active students who agreed).
-- "Finish" publishes it: it lands in each person's 📒 Notebook, and the new words go into their
-- My words flashcards (only words they don't have yet). Students can't edit tutor blocks.
-- (Raise hand + timed write-along come in the next steps.)
-- =====================================================================

-- 1) notification kinds (keeps every kind that already exists)
do $$
declare ks text[];
begin
  select array(
    select k from unnest(array['seat_offer','join_request','approved','declined','cancelled','reminder_24h','reminder_15m',
      'new_joiner','changed','invited','chat','report','session_match','reschedule','reminder_prep','word_fixed',
      'echo_new','echo_result','duel_done','new_member',
      'tutor_invite','tutor_request','tutor_yes','tutor_task','tutor_nudge','tutor_post','tutor_apply','tutor_decided','board_new']) k
    union
    select distinct kind from public.notifications where kind is not null
  ) into ks;
  alter table public.notifications drop constraint if exists notifications_kind_check;
  execute format('alter table public.notifications add constraint notifications_kind_check check (kind = any (%L::text[]))', ks);
end $$;

create table if not exists public.lesson_boards (
  id            bigserial primary key,
  tutor         uuid not null references auth.users(id) on delete cascade,
  title         text not null check (char_length(title) between 1 and 80),
  lang          text check (lang is null or lang ~ '^[a-z]{2,3}$'),
  activity_id   uuid references public.activities(id) on delete set null,   -- a session
  link_id       bigint references public.tutor_students(id) on delete set null,  -- one student
  group_id      bigint references public.tutor_groups(id) on delete set null,    -- one group
  status        text not null default 'live' check (status in ('live','published')),
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  published_at  timestamptz,
  check (num_nonnulls(activity_id, link_id, group_id) = 1)
);
create index if not exists lesson_boards_tutor on public.lesson_boards (tutor, created_at desc);
create unique index if not exists lesson_boards_one_per_session on public.lesson_boards (activity_id) where activity_id is not null;

create table if not exists public.lesson_blocks (
  id          bigserial primary key,
  board_id    bigint not null references public.lesson_boards(id) on delete cascade,
  kind        text not null check (kind in ('words','correction','grammar','phrase','next','note')),
  data        jsonb not null check (pg_column_size(data) <= 6000),
  author      uuid not null references auth.users(id) on delete cascade,
  created_at  timestamptz not null default now()
);
create index if not exists lesson_blocks_board on public.lesson_blocks (board_id, id);

-- who received a published board (their Notebook)
create table if not exists public.lesson_readers (
  board_id    bigint not null references public.lesson_boards(id) on delete cascade,
  user_id     uuid not null references auth.users(id) on delete cascade,
  words_added int not null default 0,
  starred     boolean not null default false,
  primary key (board_id, user_id)
);
create index if not exists lesson_readers_user on public.lesson_readers (user_id);

alter table public.lesson_boards enable row level security;
alter table public.lesson_blocks enable row level security;
alter table public.lesson_readers enable row level security;
revoke all on public.lesson_boards, public.lesson_blocks, public.lesson_readers from anon, authenticated;

-- people in the lesson right now (not the tutor)
create or replace function public.pt_board_people(b public.lesson_boards)
returns setof uuid language sql stable security definer set search_path = public as $$
  select p.user_id from participants p where b.activity_id is not null and p.activity_id = b.activity_id
     and p.status in ('joined','attended') and p.user_id <> b.tutor
  union
  select s.student from tutor_students s where b.link_id is not null and s.id = b.link_id and s.status = 'active' and s.consent_at is not null
  union
  select s.student from tutor_students s where b.group_id is not null and s.group_id = b.group_id and s.tutor = b.tutor
     and s.status = 'active' and s.consent_at is not null;
$$;

create or replace function public.pt_board_can_see(p_board bigint, p_user uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from lesson_boards b where b.id = p_board and (
       b.tutor = p_user
    or (exists (select 1 from lesson_readers r where r.board_id = b.id and r.user_id = p_user))
    or (b.status = 'live' and p_user in (select pt_board_people(b)))
  ) and not pt_blocked_between(b.tutor, p_user));
$$;

-- clean the data of one block (keeps only known fields, trimmed and short)
create or replace function public.pt_block_clean(p_kind text, d jsonb)
returns jsonb language plpgsql immutable as $$
declare t text := '';
begin
  if p_kind = 'words' then
    return jsonb_build_object('items', coalesce((select jsonb_agg(jsonb_build_object('w', left(trim(x->>'w'),80), 'm', left(trim(coalesce(x->>'m','')),120), 'ex', nullif(left(trim(coalesce(x->>'ex','')),200),'')))
            from (select x from jsonb_array_elements(coalesce(d->'items','[]'::jsonb)) x limit 30) q where coalesce(trim(x->>'w'),'') <> ''), '[]'::jsonb));
  elsif p_kind = 'correction' then
    return jsonb_build_object('wrong', left(trim(coalesce(d->>'wrong','')),240), 'right', left(trim(coalesce(d->>'right','')),240), 'why', nullif(left(trim(coalesce(d->>'why','')),240),''));
  elsif p_kind = 'grammar' then
    return jsonb_build_object('title', left(trim(coalesce(d->>'title','')),80), 'body', left(trim(coalesce(d->>'body','')),1200));
  elsif p_kind = 'phrase' then
    return jsonb_build_object('text', left(trim(coalesce(d->>'text','')),200), 'meaning', nullif(left(trim(coalesce(d->>'meaning','')),200),''));
  else
    return jsonb_build_object('text', left(trim(coalesce(d->>'text','')),1200));
  end if;
end $$;

-- ---------- tutor ----------
-- (lesson_prep.sql adds a 6th argument; drop it so re-running this file never leaves two versions. Re-run lesson_prep.sql after this.)
drop function if exists public.pt_board_create(text, text, uuid, bigint, bigint, boolean);
create or replace function public.pt_board_create(p_title text, p_lang text, p_activity uuid default null, p_link bigint default null, p_group bigint default null)
returns bigint language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); v_id bigint; v_title text := nullif(left(trim(coalesce(p_title,'')),80),'');
begin
  if me is null then raise exception 'sign_in_required'; end if;
  if not exists (select 1 from profiles where id = me and tutor_on) then raise exception 'tutor_off'; end if;
  if num_nonnulls(p_activity, p_link, p_group) <> 1 then raise exception 'board_who'; end if;
  if p_activity is not null then
    if not exists (select 1 from activities where id = p_activity and host_id = me) then raise exception 'board_who'; end if;
    select id into v_id from lesson_boards where activity_id = p_activity;
    if v_id is not null then return v_id; end if;
    v_title := coalesce(v_title, (select left(title,80) from activities where id = p_activity));
  elsif p_link is not null then
    if not exists (select 1 from tutor_students where id = p_link and tutor = me and status = 'active') then raise exception 'board_who'; end if;
  else
    if not exists (select 1 from tutor_groups where id = p_group and tutor = me) then raise exception 'board_who'; end if;
  end if;
  if (select count(*) from lesson_boards where tutor = me and created_at > now() - interval '1 day') >= 30 then raise exception 'slow_down'; end if;
  insert into lesson_boards(tutor, title, lang, activity_id, link_id, group_id)
  values (me, coalesce(v_title, 'Lesson'), nullif(p_lang,''), p_activity, p_link, p_group) returning id into v_id;
  return v_id;
end $$;

create or replace function public.pt_board_block_save(p_board bigint, p_id bigint, p_kind text, p_data jsonb)
returns bigint language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); v_id bigint; d jsonb;
begin
  if me is null then raise exception 'sign_in_required'; end if;
  if not exists (select 1 from lesson_boards where id = p_board and tutor = me) then raise exception 'not_found'; end if;
  d := pt_block_clean(p_kind, coalesce(p_data,'{}'::jsonb));
  if p_id is null then
    if (select count(*) from lesson_blocks where board_id = p_board) >= 120 then raise exception 'slow_down'; end if;
    insert into lesson_blocks(board_id, kind, data, author) values (p_board, p_kind, d, me) returning id into v_id;
  else
    update lesson_blocks set data = d where id = p_id and board_id = p_board and kind = p_kind returning id into v_id;
    if v_id is null then raise exception 'not_found'; end if;
  end if;
  update lesson_boards set updated_at = now() where id = p_board;
  return v_id;
end $$;

create or replace function public.pt_board_block_delete(p_id bigint)
returns void language plpgsql security definer set search_path = public as $$
begin
  delete from lesson_blocks k using lesson_boards b where k.id = p_id and b.id = k.board_id and b.tutor = auth.uid();
end $$;

create or replace function public.pt_board_rename(p_board bigint, p_title text)
returns void language plpgsql security definer set search_path = public as $$
begin
  update lesson_boards set title = coalesce(nullif(left(trim(coalesce(p_title,'')),80),''), title), updated_at = now()
   where id = p_board and tutor = auth.uid();
end $$;

-- Finish: notebook for everyone in the lesson + new words into their My words
create or replace function public.pt_board_publish(p_board bigint)
returns int language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); b lesson_boards; u uuid; n int := 0; w jsonb; added int; lg text;
begin
  if me is null then raise exception 'sign_in_required'; end if;
  select * into b from lesson_boards where id = p_board and tutor = me;
  if b.id is null then raise exception 'not_found'; end if;
  lg := coalesce(b.lang, 'de');
  for u in select pt_board_people(b) loop
    continue when pt_blocked_between(me, u);
    added := 0;
    for w in select x from lesson_blocks k, jsonb_array_elements(k.data->'items') x where k.board_id = b.id and k.kind = 'words' loop
      continue when coalesce(w->>'w','') = '' or coalesce(w->>'m','') = '';
      if not exists (select 1 from my_words where user_id = u and lang = lg and lower(word) = lower(w->>'w'))
         and (select count(*) from my_words where user_id = u) < 1000 then
        insert into my_words(user_id, lang, word, meaning, example, src)
        values (u, lg, left(w->>'w',80), left(w->>'m',120), nullif(left(coalesce(w->>'ex',''),240),''), left('📒 ' || b.title, 80));
        added := added + 1;
      end if;
    end loop;
    insert into lesson_readers(board_id, user_id, words_added) values (b.id, u, added)
    on conflict (board_id, user_id) do update set words_added = lesson_readers.words_added + excluded.words_added;
    perform pt_notify(u, 'board_new', b.activity_id, 'board_new:' || b.id::text || ':' || u::text,
                      jsonb_build_object('from_user', me, 'board', b.id, 'title', b.title, 'words', added));
    n := n + 1;
  end loop;
  update lesson_boards set status = 'published', published_at = coalesce(published_at, now()), updated_at = now() where id = b.id;
  return n;
end $$;

-- ---------- reading ----------
create or replace function public.pt_board_get(p_board bigint)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid(); b lesson_boards;
begin
  if me is null then raise exception 'sign_in_required'; end if;
  if not pt_board_can_see(p_board, me) then return null; end if;
  select * into b from lesson_boards where id = p_board;
  return jsonb_build_object('id', b.id, 'title', b.title, 'lang', b.lang, 'status', b.status, 'mine', b.tutor = me,
      'activity_id', b.activity_id, 'link_id', b.link_id, 'group_id', b.group_id,
      'group', (select name from tutor_groups g where g.id = b.group_id),
      'student', (select pt_tutor_card(s.student) from tutor_students s where s.id = b.link_id and b.tutor = me),
      'created_at', b.created_at, 'updated_at', b.updated_at, 'published_at', b.published_at,
      'tutor', pt_tutor_card(b.tutor),
      'people', case when b.tutor = me then (select count(*) from pt_board_people(b)) end,
      'starred', (select r.starred from lesson_readers r where r.board_id = b.id and r.user_id = me),
      'blocks', coalesce((select jsonb_agg(jsonb_build_object('id', k.id, 'kind', k.kind, 'data', k.data, 'at', k.created_at) order by k.id)
                           from lesson_blocks k where k.board_id = b.id), '[]'::jsonb));
end $$;

-- the board of a session, if I may see it (for the session page)
create or replace function public.pt_board_for_session(p_activity uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('id', b.id, 'status', b.status, 'title', b.title)
    from lesson_boards b where b.activity_id = p_activity and pt_board_can_see(b.id, auth.uid());
$$;

-- tutor: my boards
create or replace function public.pt_board_mine()
returns setof jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('id', b.id, 'title', b.title, 'lang', b.lang, 'status', b.status, 'created_at', b.created_at, 'published_at', b.published_at,
           'activity_id', b.activity_id, 'group', (select name from tutor_groups g where g.id = b.group_id),
           'student', (select pt_tutor_card(s.student) from tutor_students s where s.id = b.link_id),
           'blocks', (select count(*) from lesson_blocks k where k.board_id = b.id),
           'readers', (select count(*) from lesson_readers r where r.board_id = b.id))
    from lesson_boards b where b.tutor = auth.uid()
   order by b.created_at desc limit 100;
$$;

-- student: my Notebook (published boards I received), newest first, with all blocks
create or replace function public.pt_my_notebook()
returns setof jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('id', b.id, 'title', b.title, 'lang', b.lang, 'published_at', b.published_at, 'tutor', pt_tutor_card(b.tutor),
           'starred', r.starred, 'words_added', r.words_added,
           'blocks', coalesce((select jsonb_agg(jsonb_build_object('id', k.id, 'kind', k.kind, 'data', k.data) order by k.id)
                                from lesson_blocks k where k.board_id = b.id), '[]'::jsonb))
    from lesson_readers r join lesson_boards b on b.id = r.board_id
   where r.user_id = auth.uid() and not pt_blocked_between(b.tutor, auth.uid())
   order by b.published_at desc nulls last limit 200;
$$;

create or replace function public.pt_notebook_star(p_board bigint, p_on boolean)
returns void language sql security definer set search_path = public as $$
  update lesson_readers set starred = coalesce(p_on, false) where board_id = p_board and user_id = auth.uid();
$$;

grant execute on function public.pt_board_create(text, text, uuid, bigint, bigint), public.pt_board_block_save(bigint, bigint, text, jsonb),
  public.pt_board_block_delete(bigint), public.pt_board_rename(bigint, text), public.pt_board_publish(bigint), public.pt_board_get(bigint),
  public.pt_board_for_session(uuid), public.pt_board_mine(), public.pt_my_notebook(), public.pt_notebook_star(bigint, boolean) to authenticated;
revoke execute on function public.pt_board_create(text, text, uuid, bigint, bigint), public.pt_board_block_save(bigint, bigint, text, jsonb),
  public.pt_board_block_delete(bigint), public.pt_board_rename(bigint, text), public.pt_board_publish(bigint), public.pt_board_get(bigint),
  public.pt_board_for_session(uuid), public.pt_board_mine(), public.pt_my_notebook(), public.pt_notebook_star(bigint, boolean) from anon, public;
revoke execute on function public.pt_board_people(public.lesson_boards), public.pt_board_can_see(bigint, uuid), public.pt_block_clean(text, jsonb) from anon, authenticated, public;
notify pgrst, 'reload schema';
