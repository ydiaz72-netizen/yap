-- =====================================================================
-- PonteTalk · ⚔️ Battle step 2: live team sprint inside ONE lesson (Lesson Board)
-- Run once in Supabase → SQL Editor, AFTER lesson_links.sql. Safe to run again.
--
-- The tutor starts a 3–10 minute sprint on a LIVE board: the app splits the people in the lesson into 2–4 teams
-- (latecomers join the smallest team). Everyone plays the same game on their own phone.
-- Score = right answers during the sprint ÷ team size. The board shows a live scoreboard with team names.
-- No individual scores are shown.
-- =====================================================================

create table if not exists public.lesson_sprints (
  id         bigint generated always as identity primary key,
  board_id   bigint not null references public.lesson_boards(id) on delete cascade,
  game       text not null check (game in ('sb','bb','conj','hangman','cards','split')),
  lang       text not null default 'de' check (lang in ('de','es','en')),
  teams      smallint not null check (teams between 2 and 4),
  opened_at  timestamptz not null default now(),
  closes_at  timestamptz not null
);
create index if not exists lesson_sprints_board on public.lesson_sprints(board_id);
create table if not exists public.lesson_sprint_members (
  sprint_id bigint not null references public.lesson_sprints(id) on delete cascade,
  user_id   uuid not null references auth.users(id) on delete cascade,
  team      smallint not null check (team between 1 and 4),
  primary key (sprint_id, user_id)
);
alter table public.lesson_sprints enable row level security;
alter table public.lesson_sprint_members enable row level security;
revoke all on public.lesson_sprints, public.lesson_sprint_members from anon, authenticated;

create or replace function public.pt_sprint_start(p_board bigint, p_game text, p_lang text, p_mins int, p_teams int)
returns bigint language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); b lesson_boards; ppl uuid[]; nt int; nid bigint; i int := 0; u uuid;
begin
  if me is null then raise exception 'sign_in_required'; end if;
  select * into b from lesson_boards where id = p_board and tutor = me;
  if b.id is null then raise exception 'not_found'; end if;
  if b.status <> 'live' then raise exception 'board_closed'; end if;
  if p_game not in ('sb','bb','conj','hangman','cards','split') then raise exception 'sprint_game'; end if;
  if exists (select 1 from lesson_sprints where board_id = b.id and closes_at > now()) then raise exception 'sprint_open'; end if;
  select array(select x from (select pt_board_people(b) x) q where not pt_blocked_between(me, x) order by random()) into ppl;
  if cardinality(ppl) < 2 then raise exception 'sprint_people'; end if;
  nt := least(greatest(coalesce(p_teams,2),2), 4, cardinality(ppl));
  insert into lesson_sprints(board_id, game, lang, teams, closes_at)
  values (b.id, p_game, coalesce(p_lang, b.lang, 'de'), nt, now() + make_interval(mins => least(10, greatest(3, coalesce(p_mins,5)))))
  returning id into nid;
  foreach u in array ppl loop
    insert into lesson_sprint_members(sprint_id, user_id, team) values (nid, u, (i % nt) + 1); i := i + 1;
  end loop;
  return nid;
end $$;

create or replace function public.pt_sprint_stop(p_id bigint)
returns void language plpgsql security definer set search_path = public as $$
begin
  update lesson_sprints s set closes_at = now() from lesson_boards b
   where s.id = p_id and b.id = s.board_id and b.tutor = auth.uid() and s.closes_at > now();
end $$;

-- latecomers: join the smallest team while the sprint runs
create or replace function public.pt_sprint_join(p_id bigint)
returns int language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); s lesson_sprints; b lesson_boards; t int;
begin
  select * into s from lesson_sprints where id = p_id;
  select * into b from lesson_boards where id = s.board_id;
  if s.id is null or b.status <> 'live' or not (me in (select pt_board_people(b))) or pt_blocked_between(b.tutor, me) then raise exception 'not_found'; end if;
  select team into t from lesson_sprint_members where sprint_id = s.id and user_id = me;
  if t is not null then return t; end if;
  if s.closes_at <= now() then raise exception 'sprint_closed'; end if;
  select g into t from generate_series(1, s.teams) g
    order by (select count(*) from lesson_sprint_members m where m.sprint_id = s.id and m.team = g), g limit 1;
  insert into lesson_sprint_members(sprint_id, user_id, team) values (s.id, me, t) on conflict do nothing;
  return t;
end $$;

-- everyone on the board: all sprints with team scores (no individual scores)
create or replace function public.pt_sprint_list(p_board bigint)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if not pt_board_can_see(p_board, me) then return '[]'::jsonb; end if;
  return coalesce((select jsonb_agg(jsonb_build_object(
      'id', s.id, 'at', s.opened_at, 'game', s.game, 'lang', s.lang, 'teams', s.teams,
      'open', s.closes_at > now(), 'left', greatest(0, ceil(extract(epoch from s.closes_at - now())))::int,
      'mins', round(extract(epoch from s.closes_at - s.opened_at) / 60)::int,
      'my_team', (select m.team from lesson_sprint_members m where m.sprint_id = s.id and m.user_id = me),
      'score', (select jsonb_agg(jsonb_build_object('team', t.team, 'names', t.names, 'size', t.size, 'ok', t.ok,
                    'avg', case when t.size > 0 then round(t.ok::numeric / t.size, 1) else 0 end) order by t.team)
                  from (select m.team, count(*) size,
                          jsonb_agg(split_part(coalesce(p.display_name,'?'),' ',1) order by p.display_name) names,
                          coalesce(sum((select count(*) from learn_log l where l.user_id = m.user_id and l.ok
                              and l.at >= s.opened_at and l.at < s.closes_at and coalesce(l.lang,'de') = s.lang
                              and l.game = any(case when s.game = 'sb' then array['sb','sx'] else array[s.game] end))),0) ok
                          from lesson_sprint_members m left join profiles p on p.id = m.user_id
                         where m.sprint_id = s.id group by m.team) t)
    ) order by s.opened_at) from lesson_sprints s where s.board_id = p_board), '[]'::jsonb);
end $$;

grant execute on function public.pt_sprint_start(bigint,text,text,int,int), public.pt_sprint_stop(bigint), public.pt_sprint_join(bigint), public.pt_sprint_list(bigint) to authenticated;
revoke execute on function public.pt_sprint_start(bigint,text,text,int,int), public.pt_sprint_stop(bigint), public.pt_sprint_join(bigint), public.pt_sprint_list(bigint) from anon, public;
notify pgrst, 'reload schema';
