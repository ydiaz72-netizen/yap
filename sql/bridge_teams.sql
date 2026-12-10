-- =====================================================================
-- PonteTalk · 🏆 Bridge League (weekly challenge for teams)
-- Needs: blocking.sql, account_holds.sql. Run once in Supabase → SQL Editor.
-- Safe to run again (it never deletes leagues or scores).
--
-- How it works
--   * Someone creates a league and gets a link (/?league=CODE).
--     People with the link make a team or join one (1 to 3 people).
--   * Every week (Monday 00:00 to Sunday 23:59, Berlin time): one subject,
--     20 questions, the same for everybody. Each answer is saved at once,
--     so closing the app can't be used to start over.
--   * Team points = average of its members (0 to 100). Members who don't
--     play count as 0, except people who joined during that week.
--   * Live bonus: +5 for winning a Bridge Race against another team of the
--     league, at most 2 wins a week. It only counts when someone from each
--     team confirms the same result (the app does that by itself).
--   * When a week ends its points are frozen. The best team gets a 🏆.
-- All access goes through the pt_tl_* functions (tables are locked).
-- =====================================================================

create table if not exists public.tl_leagues (
  id         uuid primary key default gen_random_uuid(),
  code       text not null unique check (code ~ '^[A-Z0-9]{6}$'),
  name       text not null check (char_length(name) between 2 and 40),
  lang       text not null check (lang in ('de','es','en')),
  lvl        text not null check (lvl in ('A1','A2','B1')),
  subj       text not null default 'auto',
  owner      uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);
create table if not exists public.tl_teams (
  id         uuid primary key default gen_random_uuid(),
  league_id  uuid not null references public.tl_leagues(id) on delete cascade,
  name       text not null check (char_length(name) between 2 and 24),
  created_at timestamptz not null default now()
);
create unique index if not exists tl_teams_name_idx on public.tl_teams(league_id, lower(name));
create table if not exists public.tl_members (
  league_id uuid not null references public.tl_leagues(id) on delete cascade,
  team_id   uuid not null references public.tl_teams(id) on delete cascade,
  user_id   uuid not null references auth.users(id) on delete cascade,
  joined_at timestamptz not null default now(),
  primary key (league_id, user_id)
);
create index if not exists tl_members_user_idx on public.tl_members(user_id);
create index if not exists tl_members_team_idx on public.tl_members(team_id);
-- people the league owner removed can't come back with the link
create table if not exists public.tl_removed (
  league_id uuid not null references public.tl_leagues(id) on delete cascade,
  user_id   uuid not null references auth.users(id) on delete cascade,
  primary key (league_id, user_id)
);
-- the subject of a week is fixed as soon as the first person plays
create table if not exists public.tl_weeks (
  league_id uuid not null references public.tl_leagues(id) on delete cascade,
  week      date not null,
  subj      text not null,
  lvl       text not null,
  primary key (league_id, week)
);
create table if not exists public.tl_plays (
  league_id  uuid not null references public.tl_leagues(id) on delete cascade,
  week       date not null,
  user_id    uuid not null references auth.users(id) on delete cascade,
  n          int  not null default 0 check (n between 0 and 20),
  score      int  not null default 0 check (score between 0 and n),
  updated_at timestamptz not null default now(),
  primary key (league_id, week, user_id)
);
create table if not exists public.tl_live (
  league_id uuid not null references public.tl_leagues(id) on delete cascade,
  gid       text not null check (gid ~ '^[a-z0-9]{6,24}$'),
  user_id   uuid not null references auth.users(id) on delete cascade,
  team_id   uuid not null references public.tl_teams(id) on delete cascade,
  week      date not null,
  won       boolean not null,
  at        timestamptz not null default now(),
  primary key (league_id, gid, user_id)
);
create table if not exists public.tl_results (
  league_id uuid not null references public.tl_leagues(id) on delete cascade,
  week      date not null,
  team_id   uuid not null references public.tl_teams(id) on delete cascade,
  pts       int  not null,
  primary key (league_id, week, team_id)
);

alter table public.tl_leagues enable row level security;
alter table public.tl_teams   enable row level security;
alter table public.tl_members enable row level security;
alter table public.tl_removed enable row level security;
alter table public.tl_weeks   enable row level security;
alter table public.tl_plays   enable row level security;
alter table public.tl_live    enable row level security;
alter table public.tl_results enable row level security;
-- No policies on purpose: only the functions below can read/write.
revoke all on public.tl_leagues, public.tl_teams, public.tl_members, public.tl_removed, public.tl_weeks, public.tl_plays, public.tl_live, public.tl_results from anon, authenticated;

-- ---------- helpers (not callable from the app) ----------
create or replace function public.pt_tl_week() returns date language sql stable set search_path = public as $$
  select date_trunc('week', now() at time zone 'Europe/Berlin')::date; $$;

create or replace function public.pt_tl_subjects(p_lang text) returns text[] language sql immutable as $$
  select case when p_lang = 'de' then array['akk','gender','dat','past','two','verb','prep','vocab'] else array['vocab','verb','past'] end; $$;

-- subject of a week: fixed row, or the league's own choice, or the rotation
create or replace function public.pt_tl_subj(l tl_leagues, w date) returns text language sql stable security definer set search_path = public as $$
  select coalesce((select subj from tl_weeks where league_id = l.id and week = w),
    case when l.subj <> 'auto' then l.subj
         else (pt_tl_subjects(l.lang))[1 + ((w - date '2026-12-07') / 7 % cardinality(pt_tl_subjects(l.lang)) + cardinality(pt_tl_subjects(l.lang))) % cardinality(pt_tl_subjects(l.lang))] end); $$;

create or replace function public.pt_tl_wins(p_league uuid, w date, p_team uuid) returns int language sql stable security definer set search_path = public as $$
  select least(2, count(*))::int from (
    select gid from tl_live where league_id = p_league and week = w group by gid
    having bool_or(won and team_id = p_team)                 -- my team says we won
       and not bool_or(won and team_id <> p_team)            -- nobody else claims the win
       and not bool_or(not won and team_id = p_team)         -- my own team agrees
       and bool_or(not won and team_id <> p_team)) g; $$;    -- another team confirms it lost

create or replace function public.pt_tl_pts(p_league uuid, w date, p_team uuid) returns int language sql stable security definer set search_path = public as $$
  select coalesce(round(100.0 * sum(coalesce(p.score,0)) / nullif(20 * count(*),0)),0)::int + 5 * pt_tl_wins(p_league, w, p_team)
  from tl_members m left join tl_plays p on p.league_id = m.league_id and p.user_id = m.user_id and p.week = w
  where m.team_id = p_team and (p.user_id is not null or (m.joined_at at time zone 'Europe/Berlin')::date < w); $$;

-- freeze finished weeks (runs before anything that could change a team)
create or replace function public.pt_tl_close(p_league uuid) returns void language plpgsql security definer set search_path = public as $$
declare w date;
begin
  perform 1 from tl_leagues where id = p_league for update;
  for w in select distinct week from tl_plays where league_id = p_league and week < pt_tl_week()
           union select distinct week from tl_live where league_id = p_league and week < pt_tl_week()
  loop
    if not exists(select 1 from tl_results r where r.league_id = p_league and r.week = w) then
      insert into tl_results(league_id, week, team_id, pts)
      select p_league, w, t.id, pt_tl_pts(p_league, w, t.id) from tl_teams t
       where t.league_id = p_league and (t.created_at at time zone 'Europe/Berlin')::date < w + 7;
    end if;
  end loop;
end $$;

-- leaving or deleting an account never leaves an empty team or a league without an owner
create or replace function public.pt_tl_member_gone() returns trigger language plpgsql security definer set search_path = public as $$
begin
  delete from tl_teams t where t.id = old.team_id and not exists(select 1 from tl_members where team_id = old.team_id);
  if not exists(select 1 from tl_members where league_id = old.league_id) then delete from tl_leagues where id = old.league_id;
  else update tl_leagues l set owner = (select user_id from tl_members where league_id = l.id order by joined_at, user_id limit 1)
        where l.id = old.league_id and (l.owner is null or l.owner = old.user_id) and not exists(select 1 from tl_members where league_id = l.id and user_id = old.user_id);
  end if;
  return null;
end $$;
drop trigger if exists tl_member_gone on public.tl_members;
create trigger tl_member_gone after delete on public.tl_members for each row execute function public.pt_tl_member_gone();

create or replace function public.pt_tl_find(p_code text) returns tl_leagues language plpgsql stable security definer set search_path = public as $$
declare l tl_leagues;
begin
  if auth.uid() is null then raise exception 'not_signed_in'; end if;
  select * into l from tl_leagues where code = upper(trim(coalesce(p_code,'')));
  if not found then raise exception 'tl_missing'; end if;
  return l;
end $$;

create or replace function public.pt_tl_json(p_id uuid) returns jsonb language sql stable security definer set search_path = public as $$
  with l as (select * from tl_leagues where id = p_id), w as (select pt_tl_week() as w),
  t as (select t.id, t.name, t.created_at, pt_tl_pts(p_id, (select w from w), t.id) as pts, pt_tl_wins(p_id, (select w from w), t.id) as wins,
          coalesce((select sum(r.pts) from tl_results r where r.team_id = t.id),0) as before,
          (select count(*) from tl_results r where r.team_id = t.id and r.pts > 0 and r.pts = (select max(x.pts) from tl_results x where x.league_id = p_id and x.week = r.week)) as cups,
          (select jsonb_agg(jsonb_build_object('id', m.user_id, 'name', coalesce(pr.display_name,'Member'), 'me', m.user_id = auth.uid(), 'n', coalesce(p.n,0), 'score', coalesce(p.score,0)) order by m.joined_at, m.user_id)
             from tl_members m left join profiles pr on pr.id = m.user_id left join tl_plays p on p.league_id = p_id and p.user_id = m.user_id and p.week = (select w from w)
            where m.team_id = t.id) as members
        from tl_teams t where t.league_id = p_id)
  select jsonb_build_object('code', l.code, 'name', l.name, 'lang', l.lang, 'own_subj', l.subj,
    'lvl', coalesce((select lvl from tl_weeks where league_id = l.id and week = (select w from w)), l.lvl), 'own_lvl', l.lvl,
    'subj', pt_tl_subj(l, (select w from w)), 'week', (select w from w), 'ends_at', ((select w from w) + 7)::timestamp at time zone 'Europe/Berlin',
    'owner', l.owner = auth.uid(),
    'my_team', (select team_id from tl_members where league_id = l.id and user_id = auth.uid()),
    'play', (select jsonb_build_object('n', n, 'score', score) from tl_plays where league_id = l.id and user_id = auth.uid() and week = (select w from w)),
    'last', (select jsonb_build_object('week', r.week, 'pts', max(r.pts), 'teams', jsonb_agg(tt.name)) from tl_results r join tl_teams tt on tt.id = r.team_id
              where r.league_id = l.id and r.pts > 0 and r.week = (select max(week) from tl_results where league_id = l.id)
                and r.pts = (select max(x.pts) from tl_results x where x.league_id = l.id and x.week = r.week) group by r.week),
    'teams', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'name', name, 'pts', pts, 'wins', wins, 'total', before + pts, 'cups', cups, 'members', coalesce(members,'[]'::jsonb)) order by pts desc, before desc, created_at) from t), '[]'::jsonb))
  from l; $$;

-- ---------- what the app calls ----------
create or replace function public.pt_tl_get(p_code text) returns jsonb language plpgsql security definer set search_path = public as $$
declare l tl_leagues;
begin l := pt_tl_find(p_code); perform pt_tl_close(l.id); return pt_tl_json(l.id); end $$;

create or replace function public.pt_tl_mine() returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('code', l.code, 'name', l.name, 'lang', l.lang, 'team', t.name,
      'n', coalesce((select n from tl_plays p where p.league_id = l.id and p.user_id = auth.uid() and p.week = pt_tl_week()),0)) order by m.joined_at desc), '[]'::jsonb)
  from tl_members m join tl_leagues l on l.id = m.league_id join tl_teams t on t.id = m.team_id where m.user_id = auth.uid(); $$;

create or replace function public.pt_tl_join(p_code text, p_team uuid, p_name text) returns jsonb language plpgsql security definer set search_path = public as $$
declare l tl_leagues; tid uuid; nm text := trim(regexp_replace(coalesce(p_name,''),'\s+',' ','g'));
begin
  l := pt_tl_find(p_code);
  perform pt_tl_close(l.id);          -- also locks the league: two people can't take the last place
  if pt_on_hold(auth.uid()) then raise exception 'tl_blocked'; end if;
  if exists(select 1 from tl_removed where league_id = l.id and user_id = auth.uid())
     or (l.owner is not null and coalesce(pt_blocked_between(auth.uid(), l.owner), false)) then raise exception 'tl_blocked'; end if;
  if exists(select 1 from tl_members where league_id = l.id and user_id = auth.uid()) then raise exception 'tl_already'; end if;
  if (select count(*) from tl_members where user_id = auth.uid()) >= 10 then raise exception 'tl_limit'; end if;
  if p_team is not null then
    select id into tid from tl_teams where id = p_team and league_id = l.id;
    if tid is null then raise exception 'tl_missing'; end if;
    if (select count(*) from tl_members where team_id = tid) >= 3 then raise exception 'tl_full'; end if;
  else
    if char_length(nm) < 2 or char_length(nm) > 24 then raise exception 'tl_name'; end if;
    if (select count(*) from tl_teams where league_id = l.id) >= 12 then raise exception 'tl_limit'; end if;
    if exists(select 1 from tl_teams where league_id = l.id and lower(name) = lower(nm)) then raise exception 'tl_taken'; end if;
    insert into tl_teams(league_id, name) values (l.id, nm) returning id into tid;
  end if;
  insert into tl_members(league_id, team_id, user_id) values (l.id, tid, auth.uid());
  return pt_tl_json(l.id);
end $$;

create or replace function public.pt_tl_create(p_name text, p_lang text, p_lvl text, p_subj text, p_team text) returns jsonb language plpgsql security definer set search_path = public as $$
declare c text; nm text := trim(regexp_replace(coalesce(p_name,''),'\s+',' ','g'));
begin
  if auth.uid() is null then raise exception 'not_signed_in'; end if;
  if char_length(nm) < 2 or char_length(nm) > 40 then raise exception 'tl_name'; end if;
  if p_lang is null or p_lang not in ('de','es','en') or p_lvl is null or p_lvl not in ('A1','A2','B1') or p_subj is null or (p_subj <> 'auto' and p_subj <> all (pt_tl_subjects(p_lang))) then raise exception 'tl_invalid'; end if;
  if (select count(*) from tl_leagues where owner = auth.uid()) >= 5 then raise exception 'tl_limit'; end if;
  loop c := upper(substr(md5(gen_random_uuid()::text),1,6)); exit when not exists(select 1 from tl_leagues where code = c); end loop;
  insert into tl_leagues(code, name, lang, lvl, subj, owner) values (c, nm, p_lang, p_lvl, p_subj, auth.uid());
  return pt_tl_join(c, null, p_team);
end $$;

-- settings apply from now if nobody has played this week, otherwise from Monday
create or replace function public.pt_tl_edit(p_code text, p_lvl text, p_subj text) returns jsonb language plpgsql security definer set search_path = public as $$
declare l tl_leagues;
begin
  l := pt_tl_find(p_code); if l.owner is distinct from auth.uid() then raise exception 'tl_owner'; end if;
  if p_lvl is null or p_lvl not in ('A1','A2','B1') or p_subj is null or (p_subj <> 'auto' and p_subj <> all (pt_tl_subjects(l.lang))) then raise exception 'tl_invalid'; end if;
  update tl_leagues set lvl = p_lvl, subj = p_subj where id = l.id; return pt_tl_json(l.id);
end $$;

create or replace function public.pt_tl_leave(p_code text) returns void language plpgsql security definer set search_path = public as $$
declare l tl_leagues;
begin l := pt_tl_find(p_code); perform pt_tl_close(l.id); delete from tl_members where league_id = l.id and user_id = auth.uid(); end $$;

create or replace function public.pt_tl_kick(p_code text, p_user uuid) returns jsonb language plpgsql security definer set search_path = public as $$
declare l tl_leagues;
begin
  l := pt_tl_find(p_code); if l.owner is distinct from auth.uid() or p_user = auth.uid() then raise exception 'tl_owner'; end if;
  perform pt_tl_close(l.id);
  delete from tl_members where league_id = l.id and user_id = p_user;
  if found then insert into tl_removed(league_id, user_id) values (l.id, p_user) on conflict do nothing; end if;
  return pt_tl_json(l.id);
end $$;

create or replace function public.pt_tl_delete(p_code text) returns void language plpgsql security definer set search_path = public as $$
declare l tl_leagues;
begin l := pt_tl_find(p_code); if l.owner is distinct from auth.uid() then raise exception 'tl_owner'; end if; delete from tl_leagues where id = l.id; end $$;

-- start or continue this week's challenge
create or replace function public.pt_tl_start(p_code text) returns jsonb language plpgsql security definer set search_path = public as $$
declare l tl_leagues; w date := pt_tl_week(); p tl_plays; wk tl_weeks;
begin
  l := pt_tl_find(p_code);
  if not exists(select 1 from tl_members where league_id = l.id and user_id = auth.uid()) then raise exception 'tl_member'; end if;
  insert into tl_weeks(league_id, week, subj, lvl) values (l.id, w, pt_tl_subj(l, w), l.lvl) on conflict do nothing;
  select * into wk from tl_weeks where league_id = l.id and week = w;
  insert into tl_plays(league_id, week, user_id) values (l.id, w, auth.uid()) on conflict do nothing;
  select * into p from tl_plays where league_id = l.id and week = w and user_id = auth.uid();
  return jsonb_build_object('week', w, 'subj', wk.subj, 'lvl', wk.lvl, 'lang', l.lang, 'n', p.n, 'score', p.score);
end $$;

-- save one answer. p_n is the question number (1 to 20); sending the same one twice changes nothing
create or replace function public.pt_tl_save(p_code text, p_week date, p_n int, p_ok boolean) returns jsonb language plpgsql security definer set search_path = public as $$
declare l tl_leagues; p tl_plays;
begin
  l := pt_tl_find(p_code);
  if p_week is distinct from pt_tl_week() then raise exception 'tl_week'; end if;
  if not exists(select 1 from tl_members where league_id = l.id and user_id = auth.uid()) then raise exception 'tl_member'; end if;
  select * into p from tl_plays where league_id = l.id and week = p_week and user_id = auth.uid() for update;
  if not found or p_n is null or p_n < 1 or p_n > 20 or p_n > p.n + 1 then raise exception 'tl_invalid'; end if;
  if p_n = p.n + 1 then
    update tl_plays set n = p_n, score = score + (case when p_ok then 1 else 0 end), updated_at = now()
     where league_id = l.id and week = p_week and user_id = auth.uid() returning * into p;
  end if;
  return jsonb_build_object('n', p.n, 'score', p.score);
end $$;

-- result of a live Bridge Race, sent by every signed-in player
create or replace function public.pt_tl_live(p_code text, p_gid text, p_won boolean) returns void language plpgsql security definer set search_path = public as $$
declare l tl_leagues; tid uuid;
begin
  l := pt_tl_find(p_code);
  select team_id into tid from tl_members where league_id = l.id and user_id = auth.uid();
  if tid is null then return; end if;
  if p_won is null or p_gid is null or p_gid !~ '^[a-z0-9]{6,24}$' or (select count(*) from tl_live where user_id = auth.uid() and at > now() - interval '1 day') >= 60 then raise exception 'tl_invalid'; end if;
  insert into tl_live(league_id, gid, user_id, team_id, week, won) values (l.id, p_gid, auth.uid(), tid, pt_tl_week(), p_won) on conflict do nothing;
end $$;

revoke all on function public.pt_tl_week(), public.pt_tl_subjects(text), public.pt_tl_subj(tl_leagues,date), public.pt_tl_wins(uuid,date,uuid), public.pt_tl_pts(uuid,date,uuid), public.pt_tl_close(uuid), public.pt_tl_member_gone(), public.pt_tl_find(text), public.pt_tl_json(uuid) from public, anon, authenticated;
revoke all on function public.pt_tl_get(text), public.pt_tl_mine(), public.pt_tl_join(text,uuid,text), public.pt_tl_create(text,text,text,text,text), public.pt_tl_edit(text,text,text), public.pt_tl_leave(text), public.pt_tl_kick(text,uuid), public.pt_tl_delete(text), public.pt_tl_start(text), public.pt_tl_save(text,date,int,boolean), public.pt_tl_live(text,text,boolean) from public, anon;
grant execute on function public.pt_tl_get(text), public.pt_tl_mine(), public.pt_tl_join(text,uuid,text), public.pt_tl_create(text,text,text,text,text), public.pt_tl_edit(text,text,text), public.pt_tl_leave(text), public.pt_tl_kick(text,uuid), public.pt_tl_delete(text), public.pt_tl_start(text), public.pt_tl_save(text,date,int,boolean), public.pt_tl_live(text,text,boolean) to authenticated;

notify pgrst, 'reload schema';
