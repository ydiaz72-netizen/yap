-- =====================================================================
-- PonteTalk · 🎓 Tutor Studio: ⚔️ Battle of the classes (step 1: over days)
-- Run once in Supabase → SQL Editor, AFTER tutor_groups.sql and tutor_assign.sql. Safe to run again.
--
-- A tutor puts 2–6 of her groups into a battle: one game + language (+ optional topic), for 1–14 days.
-- Score = correct answers in that game during the battle ÷ students in the group,
-- so a small group can beat a big one. Only ACTIVE students who AGREED count.
-- Students see their own group, the other groups' names and averages, and their own count. No other students' names.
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
               'tutor_invite','tutor_request','tutor_yes','tutor_task','tutor_nudge','tutor_post','tutor_apply','tutor_decided','board_new','battle_new']
      || coalesce((select array_agg(distinct kind) from public.notifications where kind is not null), '{}')) k where k <> '') into ks;
  alter table public.notifications drop constraint if exists notifications_kind_check;
  execute format('alter table public.notifications add constraint notifications_kind_check check (kind = any (%L::text[]))', ks);
end $$;

create table if not exists public.tutor_battles (
  id           bigserial primary key,
  tutor        uuid not null references auth.users(id) on delete cascade,
  title        text not null check (char_length(title) between 1 and 60),
  game         text not null check (game in ('sb','bb','conj','hangman','cards','split')),
  lang         text not null default 'de' check (lang in ('de','es','en')),
  skills       text[] not null default '{}',
  label        text check (label is null or char_length(label) <= 80),
  starts_at    timestamptz not null default now(),
  ends_at      timestamptz not null,
  created_at   timestamptz not null default now(),
  cancelled_at timestamptz
);
create table if not exists public.tutor_battle_groups (
  battle_id bigint not null references public.tutor_battles(id) on delete cascade,
  group_id  bigint not null references public.tutor_groups(id) on delete cascade,
  primary key (battle_id, group_id)
);
create index if not exists tutor_battles_tutor on public.tutor_battles (tutor, created_at desc);
create index if not exists tutor_battle_groups_g on public.tutor_battle_groups (group_id);
alter table public.tutor_battles enable row level security;
alter table public.tutor_battle_groups enable row level security;
revoke all on public.tutor_battles, public.tutor_battle_groups from anon, authenticated;

-- the scoreboard: best average first
create or replace function public.pt_battle_score(b public.tutor_battles)
returns jsonb language sql stable security definer set search_path = public as $$
  with m as (
    select g.id gid, g.name, g.level, s.student
      from tutor_battle_groups bg join tutor_groups g on g.id = bg.group_id
      left join tutor_students s on s.group_id = g.id and s.tutor = b.tutor and s.status = 'active' and s.consent_at is not null
     where bg.battle_id = b.id),
  a as (
    select m.gid, m.student, (select count(*) from learn_log l
        where l.user_id = m.student and l.ok and l.at >= b.starts_at and l.at < least(b.ends_at, coalesce(b.cancelled_at, b.ends_at))
          and coalesce(l.lang,'de') = b.lang
          and l.game = any(case when b.game = 'sb' then array['sb','sx'] else array[b.game] end)
          and (cardinality(b.skills) = 0 or l.skill = any(b.skills))) ok
      from m where m.student is not null),
  g as (
    select m.gid, m.name, m.level, count(distinct m.student) members,
           (select count(*) from a where a.gid = m.gid and a.ok > 0) players,
           coalesce((select sum(a.ok) from a where a.gid = m.gid),0) ok
      from m group by m.gid, m.name, m.level)
  select coalesce(jsonb_agg(jsonb_build_object('g', gid, 'name', name, 'level', level, 'members', members, 'players', players, 'ok', ok,
           'avg', case when members > 0 then round(ok::numeric / members, 1) else 0 end)
         order by case when members > 0 then ok::numeric / members else 0 end desc, ok desc, name), '[]'::jsonb) from g;
$$;

create or replace function public.pt_battle_json(b public.tutor_battles)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('id', b.id, 'title', b.title, 'game', b.game, 'lang', b.lang, 'skills', to_jsonb(b.skills), 'label', b.label,
    'starts_at', b.starts_at, 'ends_at', b.ends_at, 'running', b.cancelled_at is null and now() < b.ends_at,
    'cancelled', b.cancelled_at is not null, 'score', pt_battle_score(b));
$$;

create or replace function public.pt_battle_create(p_groups bigint[], p_game text, p_lang text, p_skills text[], p_label text, p_days int, p_title text default null)
returns bigint language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); gs bigint[]; v_id bigint; r record; d int := least(14, greatest(1, coalesce(p_days,7)));
begin
  if me is null then raise exception 'sign_in_required'; end if;
  if not exists (select 1 from profiles where id = me and tutor_on) then raise exception 'not_tutor'; end if;
  select array(select distinct x from unnest(coalesce(p_groups,'{}')) x where exists (select 1 from tutor_groups g where g.id = x and g.tutor = me)) into gs;
  if cardinality(gs) < 2 or cardinality(gs) > 6 then raise exception 'battle_groups'; end if;
  if exists (select 1 from unnest(gs) x where not exists (select 1 from tutor_students s where s.group_id = x and s.tutor = me and s.status = 'active' and s.consent_at is not null))
    then raise exception 'battle_empty'; end if;
  if p_game not in ('sb','bb','conj','hangman','cards','split') then raise exception 'battle_game'; end if;
  if (select count(*) from tutor_battles where tutor = me and cancelled_at is null and ends_at > now()) >= 3 then raise exception 'slow_down'; end if;
  insert into tutor_battles(tutor, title, game, lang, skills, label, ends_at)
  values (me, left(coalesce(nullif(trim(p_title),''), (select string_agg(name, ' vs ' order by name) from tutor_groups where id = any(gs))), 60),
          p_game, coalesce(p_lang,'de'), coalesce((select array_agg(left(s,40)) from unnest(coalesce(p_skills,'{}')) s limit 20),'{}'),
          nullif(left(trim(coalesce(p_label,'')),80),''), now() + make_interval(days => d))
  returning id into v_id;
  insert into tutor_battle_groups(battle_id, group_id) select v_id, x from unnest(gs) x;
  for r in select s.student from tutor_students s where s.group_id = any(gs) and s.tutor = me and s.status = 'active' and s.consent_at is not null loop
    perform pt_notify(r.student, 'battle_new', null, 'battle_new:' || v_id::text || ':' || r.student::text,
                      jsonb_build_object('from_user', me, 'battle', v_id, 'title', (select title from tutor_battles where id = v_id)));
  end loop;
  return v_id;
end $$;

create or replace function public.pt_battle_cancel(p_id bigint)
returns void language plpgsql security definer set search_path = public as $$
begin
  update tutor_battles set cancelled_at = now() where id = p_id and tutor = auth.uid() and cancelled_at is null;
  if not found then raise exception 'not_found'; end if;
end $$;

-- tutor: battles of the last 60 days, running first
create or replace function public.pt_tutor_battles()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(pt_battle_json(b) order by (b.cancelled_at is null and now() < b.ends_at) desc, b.created_at desc), '[]'::jsonb)
    from tutor_battles b where b.tutor = auth.uid() and b.created_at > now() - interval '60 days' and b.cancelled_at is null;
$$;

-- student: battles my group is in (running, or ended in the last 7 days)
create or replace function public.pt_my_battles()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(pt_battle_json(b) || jsonb_build_object(
           'my_group', s.group_id,
           'tutor', jsonb_build_object('name', (select display_name from profiles where id = b.tutor)),
           'me_ok', (select count(*) from learn_log l where l.user_id = s.student and l.ok and l.at >= b.starts_at and l.at < b.ends_at
                       and coalesce(l.lang,'de') = b.lang and l.game = any(case when b.game = 'sb' then array['sb','sx'] else array[b.game] end)
                       and (cardinality(b.skills) = 0 or l.skill = any(b.skills))))
         order by b.ends_at), '[]'::jsonb)
    from tutor_students s join tutor_battle_groups bg on bg.group_id = s.group_id join tutor_battles b on b.id = bg.battle_id and b.tutor = s.tutor
   where s.student = auth.uid() and s.status = 'active' and s.consent_at is not null and b.cancelled_at is null
     and b.ends_at > now() - interval '7 days' and not pt_blocked_between(b.tutor, s.student);
$$;

revoke execute on function public.pt_battle_score(public.tutor_battles), public.pt_battle_json(public.tutor_battles) from anon, authenticated, public;
grant execute on function public.pt_battle_create(bigint[],text,text,text[],text,int,text), public.pt_battle_cancel(bigint),
  public.pt_tutor_battles(), public.pt_my_battles() to authenticated;
revoke execute on function public.pt_battle_create(bigint[],text,text,text[],text,int,text), public.pt_battle_cancel(bigint),
  public.pt_tutor_battles(), public.pt_my_battles() from anon, public;
notify pgrst, 'reload schema';
