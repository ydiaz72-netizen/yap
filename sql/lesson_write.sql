-- =====================================================================
-- PonteTalk · 📒 Lesson Board step 3: ⏱️ timed write-along
-- Run once in Supabase → SQL Editor, AFTER lesson_pad.sql. Safe to run again.
-- The tutor sets a prompt + a 1–5 minute timer. Everyone in the lesson writes one answer.
-- Answers stay hidden (for everyone, the tutor too) until time is up or the tutor ends it early.
-- Then they show with names, or anonymously if the tutor switched that on.
-- The tutor can hide an answer, mark it ✓, or write a correction → it lands in that student's Notebook.
-- =====================================================================

create table if not exists public.lesson_writes (
  id         bigint generated always as identity primary key,
  board_id   bigint not null references public.lesson_boards(id) on delete cascade,
  prompt     text not null check (char_length(prompt) between 1 and 300),
  secs       int  not null check (secs between 60 and 300),
  anon       boolean not null default false,
  opened_at  timestamptz not null default now(),
  closes_at  timestamptz not null
);
create index if not exists lesson_writes_board on public.lesson_writes(board_id);

create table if not exists public.lesson_write_answers (
  id         bigint generated always as identity primary key,
  write_id   bigint not null references public.lesson_writes(id) on delete cascade,
  user_id    uuid not null references auth.users(id) on delete cascade,
  body       text not null check (char_length(body) between 1 and 500),
  hidden     boolean not null default false,
  ok         boolean not null default false,
  fix        text check (fix is null or char_length(fix) <= 500),
  created_at timestamptz not null default now(),
  unique (write_id, user_id)
);
alter table public.lesson_writes enable row level security;
alter table public.lesson_write_answers enable row level security;

-- tutor: start one (only one open at a time per board)
create or replace function public.pt_write_start(p_board bigint, p_prompt text, p_mins int, p_anon boolean default false)
returns bigint language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); b lesson_boards; s int := least(5, greatest(1, coalesce(p_mins,2))) * 60; nid bigint;
begin
  if me is null then raise exception 'sign_in_required'; end if;
  select * into b from lesson_boards where id = p_board and tutor = me;
  if b.id is null then raise exception 'not_found'; end if;
  if b.status <> 'live' then raise exception 'board_closed'; end if;
  if nullif(trim(coalesce(p_prompt,'')),'') is null then raise exception 'write_prompt'; end if;
  if exists (select 1 from lesson_writes where board_id = b.id and closes_at > now()) then raise exception 'write_open'; end if;
  insert into lesson_writes(board_id, prompt, secs, anon, closes_at)
  values (b.id, left(trim(p_prompt),300), s, coalesce(p_anon,false), now() + make_interval(secs => s)) returning id into nid;
  return nid;
end $$;

-- tutor: end early
create or replace function public.pt_write_close(p_write bigint)
returns void language plpgsql security definer set search_path = public as $$
begin
  update lesson_writes w set closes_at = now() from lesson_boards b
   where w.id = p_write and b.id = w.board_id and b.tutor = auth.uid() and w.closes_at > now();
end $$;

-- tutor: switch anonymous on/off (also after reveal)
create or replace function public.pt_write_anon(p_write bigint, p_on boolean)
returns void language plpgsql security definer set search_path = public as $$
begin
  update lesson_writes w set anon = coalesce(p_on,false) from lesson_boards b
   where w.id = p_write and b.id = w.board_id and b.tutor = auth.uid();
  if not found then raise exception 'not_found'; end if;
end $$;

-- student: send / change my answer while the clock runs (the app saves as they type)
create or replace function public.pt_write_submit(p_write bigint, p_text text)
returns void language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); w lesson_writes; b lesson_boards; t text := left(trim(coalesce(p_text,'')),500);
begin
  if me is null then raise exception 'sign_in_required'; end if;
  select * into w from lesson_writes where id = p_write;
  select * into b from lesson_boards where id = w.board_id;
  if w.id is null or b.tutor = me or b.status <> 'live' or not (me in (select pt_board_people(b))) or pt_blocked_between(b.tutor, me)
    then raise exception 'not_found'; end if;
  if now() >= w.closes_at then raise exception 'write_closed'; end if;
  if t = '' then delete from lesson_write_answers where write_id = w.id and user_id = me; return; end if;
  insert into lesson_write_answers(write_id, user_id, body) values (w.id, me, t)
  on conflict (write_id, user_id) do update set body = excluded.body, created_at = now();
end $$;

-- tutor: mark an answer after the reveal. p_do: 'ok' | 'unok' | 'hide' | 'show' | 'fix' (with p_fix; empty removes)
create or replace function public.pt_write_mark(p_answer bigint, p_do text, p_fix text default null)
returns void language plpgsql security definer set search_path = public as $$
declare a lesson_write_answers; w lesson_writes;
begin
  select x.* into a from lesson_write_answers x join lesson_writes y on y.id = x.write_id join lesson_boards b on b.id = y.board_id
   where x.id = p_answer and b.tutor = auth.uid();
  if a.id is null then raise exception 'not_found'; end if;
  select * into w from lesson_writes where id = a.write_id;
  if w.closes_at > now() then raise exception 'write_open'; end if;
  update lesson_write_answers set
    ok     = case p_do when 'ok' then true when 'unok' then false when 'fix' then false else ok end,
    hidden = case p_do when 'hide' then true when 'show' then false else hidden end,
    fix    = case p_do when 'fix' then nullif(left(trim(coalesce(p_fix,'')),500),'') else fix end
  where id = a.id;
end $$;

-- everyone on the board: all write-alongs, newest last
create or replace function public.pt_write_list(p_board bigint)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid(); b lesson_boards; tutor boolean;
begin
  select * into b from lesson_boards where id = p_board;
  if b.id is null or not pt_board_can_see(b.id, me) then return '[]'::jsonb; end if;
  tutor := b.tutor = me;
  return coalesce((select jsonb_agg(jsonb_build_object(
      'id', w.id, 'at', w.opened_at, 'prompt', w.prompt, 'secs', w.secs, 'anon', w.anon,
      'left', greatest(0, ceil(extract(epoch from w.closes_at - now())))::int,
      'open', w.closes_at > now(),
      'n', (select count(*) from lesson_write_answers a where a.write_id = w.id),
      'mine', (select jsonb_build_object('id', a.id, 'body', a.body, 'ok', a.ok, 'fix', a.fix, 'hidden', a.hidden)
                 from lesson_write_answers a where a.write_id = w.id and a.user_id = me),
      'answers', case when w.closes_at > now() then '[]'::jsonb else coalesce((
         select jsonb_agg(jsonb_build_object('id', a.id, 'body', a.body, 'ok', a.ok, 'fix', a.fix, 'hidden', a.hidden,
                  'me', a.user_id = me,
                  'who', case when w.anon then null else coalesce(p.display_name, '') end) order by a.created_at)
           from lesson_write_answers a left join profiles p on p.id = a.user_id
          where a.write_id = w.id and (tutor or not a.hidden or a.user_id = me)), '[]'::jsonb) end
    ) order by w.opened_at) from lesson_writes w where w.board_id = b.id), '[]'::jsonb);
end $$;

-- Notebook: my own answers per board (with ✓ / correction)
create or replace function public.pt_my_notebook_writes()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_object_agg(x.board_id::text, x.items), '{}'::jsonb) from (
    select w.board_id, jsonb_agg(jsonb_build_object('prompt', w.prompt, 'body', a.body, 'ok', a.ok, 'fix', a.fix) order by w.opened_at) items
      from lesson_write_answers a join lesson_writes w on w.id = a.write_id
      join lesson_readers r on r.board_id = w.board_id and r.user_id = a.user_id
     where a.user_id = auth.uid()
     group by w.board_id) x;
$$;

grant execute on function public.pt_write_start(bigint,text,int,boolean), public.pt_write_close(bigint), public.pt_write_anon(bigint,boolean),
  public.pt_write_submit(bigint,text), public.pt_write_mark(bigint,text,text), public.pt_write_list(bigint), public.pt_my_notebook_writes() to authenticated;
revoke execute on function public.pt_write_start(bigint,text,int,boolean), public.pt_write_close(bigint), public.pt_write_anon(bigint,boolean),
  public.pt_write_submit(bigint,text), public.pt_write_mark(bigint,text,text), public.pt_write_list(bigint), public.pt_my_notebook_writes() from anon, public;
notify pgrst, 'reload schema';
