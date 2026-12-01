-- =====================================================================
-- PonteTalk · 📒 Lesson Board, step 2: ✋ Raise hand
-- Run once in Supabase → SQL Editor, AFTER lesson_board.sql. Safe to run again.
--
-- While a board is LIVE, people in the lesson can raise their hand and write a question (max 300 characters).
-- It waits in the tutor's queue. Approve → it appears on the board as "✋ Question from <name>" (the tutor can
-- add an answer). Dismiss → it quietly disappears. Max 3 waiting questions per person.
-- =====================================================================

alter table public.lesson_blocks drop constraint if exists lesson_blocks_kind_check;
alter table public.lesson_blocks add constraint lesson_blocks_kind_check check (kind in ('words','correction','grammar','phrase','next','note','question'));

create table if not exists public.lesson_hands (
  id          bigserial primary key,
  board_id    bigint not null references public.lesson_boards(id) on delete cascade,
  user_id     uuid not null references auth.users(id) on delete cascade,
  text        text not null check (char_length(text) between 1 and 300),
  status      text not null default 'pending' check (status in ('pending','approved','dismissed')),
  block_id    bigint references public.lesson_blocks(id) on delete set null,
  created_at  timestamptz not null default now(),
  decided_at  timestamptz
);
create index if not exists lesson_hands_board on public.lesson_hands (board_id, status, id);
alter table public.lesson_hands enable row level security;   -- no policies: functions only
revoke all on public.lesson_hands from anon, authenticated;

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
  elsif p_kind = 'question' then
    return jsonb_build_object('text', left(trim(coalesce(d->>'text','')),300), 'answer', nullif(left(trim(coalesce(d->>'answer','')),800),''));
  elsif p_kind = 'phrase' then
    return jsonb_build_object('text', left(trim(coalesce(d->>'text','')),200), 'meaning', nullif(left(trim(coalesce(d->>'meaning','')),200),''));
  else
    return jsonb_build_object('text', left(trim(coalesce(d->>'text','')),1200));
  end if;
end $$;

create or replace function public.pt_hand_raise(p_board bigint, p_text text)
returns bigint language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); b lesson_boards; v text := nullif(left(trim(coalesce(p_text,'')),300),''); v_id bigint;
begin
  if me is null then raise exception 'sign_in_required'; end if;
  select * into b from lesson_boards where id = p_board;
  if b.id is null or b.status <> 'live' or b.tutor = me or me not in (select pt_board_people(b)) or pt_blocked_between(b.tutor, me) then
    raise exception 'board_closed'; end if;
  if pt_on_hold(me) then raise exception 'account_on_hold'; end if;
  if v is null then raise exception 'hand_empty'; end if;
  if (select count(*) from lesson_hands where board_id = p_board and user_id = me and status = 'pending') >= 3 then raise exception 'hand_wait'; end if;
  if (select count(*) from lesson_hands where board_id = p_board and user_id = me) >= 20 then raise exception 'slow_down'; end if;
  insert into lesson_hands(board_id, user_id, text) values (p_board, me, v) returning id into v_id;
  return v_id;
end $$;

-- tutor: questions waiting for a decision
create or replace function public.pt_hand_queue(p_board bigint)
returns setof jsonb language sql stable security definer set search_path = public as $$
  select pt_tutor_card(h.user_id) || jsonb_build_object('id', h.id, 'text', h.text, 'at', h.created_at)
    from lesson_hands h join lesson_boards b on b.id = h.board_id
   where h.board_id = p_board and b.tutor = auth.uid() and h.status = 'pending'
   order by h.id limit 50;
$$;

create or replace function public.pt_hand_decide(p_id bigint, p_yes boolean)
returns void language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); h lesson_hands; v_block bigint;
begin
  if me is null then raise exception 'sign_in_required'; end if;
  select h2.* into h from lesson_hands h2 join lesson_boards b on b.id = h2.board_id where h2.id = p_id and b.tutor = me and h2.status = 'pending';
  if h.id is null then raise exception 'not_found'; end if;
  if p_yes then
    insert into lesson_blocks(board_id, kind, data, author) values (h.board_id, 'question', jsonb_build_object('text', h.text), h.user_id) returning id into v_block;
    update lesson_boards set updated_at = now() where id = h.board_id;
  end if;
  update lesson_hands set status = case when p_yes then 'approved' else 'dismissed' end, decided_at = now(), block_id = v_block where id = p_id;
end $$;

-- student: my questions on this board (waiting / on the board / not shown)
create or replace function public.pt_hand_mine(p_board bigint)
returns setof jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('id', h.id, 'text', h.text, 'status', h.status, 'at', h.created_at)
    from lesson_hands h where h.board_id = p_board and h.user_id = auth.uid() order by h.id desc limit 20;
$$;

-- board + notebook now show who asked a question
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
      'blocks', coalesce((select jsonb_agg(jsonb_build_object('id', k.id, 'kind', k.kind, 'data', k.data, 'at', k.created_at, 'who', case when k.author <> b.tutor then (select display_name from profiles p where p.id = k.author) end) order by k.id)
                           from lesson_blocks k where k.board_id = b.id), '[]'::jsonb));
end $$;

create or replace function public.pt_my_notebook()
returns setof jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('id', b.id, 'title', b.title, 'lang', b.lang, 'published_at', b.published_at, 'tutor', pt_tutor_card(b.tutor),
           'starred', r.starred, 'words_added', r.words_added,
           'blocks', coalesce((select jsonb_agg(jsonb_build_object('id', k.id, 'kind', k.kind, 'data', k.data, 'who', case when k.author <> b.tutor then (select display_name from profiles p where p.id = k.author) end) order by k.id)
                                from lesson_blocks k where k.board_id = b.id), '[]'::jsonb))
    from lesson_readers r join lesson_boards b on b.id = r.board_id
   where r.user_id = auth.uid() and not pt_blocked_between(b.tutor, auth.uid())
   order by b.published_at desc nulls last limit 200;
$$;

grant execute on function public.pt_hand_raise(bigint, text), public.pt_hand_queue(bigint), public.pt_hand_decide(bigint, boolean), public.pt_hand_mine(bigint) to authenticated;
revoke execute on function public.pt_hand_raise(bigint, text), public.pt_hand_queue(bigint), public.pt_hand_decide(bigint, boolean), public.pt_hand_mine(bigint) from anon, public;
revoke execute on function public.pt_block_clean(text, jsonb) from anon, authenticated, public;
notify pgrst, 'reload schema';
