-- =====================================================================
-- PonteTalk · 🎓 Tutor Studio, step 1: Connect (tutors ⇄ students)
-- Run once in Supabase → SQL Editor. Safe to run again.
-- (Needs blocking.sql and account_holds.sql, which are already live.)
--
-- Rules
--   * No payments. This only links a tutor and a student inside PonteTalk.
--   * Students opt in: "Tutors from my sessions may invite me" (off by default).
--   * Prospects = people who joined a session the tutor hosted (last 90 days)
--     AND switched that on. Shown: first name, photo, which session, when. Nothing else.
--   * A link starts as 'pending'. It only becomes 'active' when the STUDENT has agreed
--     (accepting a tutor's invite, or asking for lessons themselves) and the other side says yes.
--   * One invitation per tutor and person, ever (a student can still ask for lessons later). Max 20 invitations a day per tutor.
--   * Either side can end it anytime. Blocked people can't link. Adults (18+ confirmed) only.
--   * The table is locked: everything goes through the pt_tutor_* functions below.
-- =====================================================================

alter table public.profiles add column if not exists tutor_invites_ok boolean not null default false;
alter table public.profiles add column if not exists tutor_on boolean not null default false;

create table if not exists public.tutor_students (
  id           bigserial primary key,
  tutor        uuid not null references auth.users(id) on delete cascade,
  student      uuid not null references auth.users(id) on delete cascade,
  status       text not null default 'pending' check (status in ('pending','active','declined','ended')),
  started_by   text not null check (started_by in ('tutor','student')),
  group_label  text check (group_label is null or char_length(group_label) <= 40),   -- for the Teacher Board later
  consent_at   timestamptz,          -- when the student agreed to share their practice with this tutor
  created_at   timestamptz not null default now(),
  answered_at  timestamptz,
  ended_at     timestamptz,
  unique (tutor, student),
  check (tutor <> student)
);
create index if not exists tutor_students_student on public.tutor_students (student);
alter table public.tutor_students enable row level security;   -- no policies: functions only
revoke all on public.tutor_students from anon, authenticated;

-- did p_student join a session p_tutor hosted (started, not cancelled, last 90 days)?
create or replace function public.pt_tutor_met(p_tutor uuid, p_student uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from activities a join participants p on p.activity_id = a.id
     where a.host_id = p_tutor and p.user_id = p_student and p.user_id <> a.host_id
       and p.status in ('joined','attended') and coalesce(a.status,'') <> 'cancelled'
       and a.starts_at <= now() and a.starts_at > now() - interval '90 days');
$$;

create or replace function public.pt_tutor_card(p_user uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('user_id', p.id, 'name', p.display_name, 'avatar_url', p.avatar_url)
    from profiles p where p.id = p_user;
$$;

-- ---------- switches ----------
create or replace function public.pt_tutor_set(p_invites_ok boolean default null, p_tutor_on boolean default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'sign_in_required'; end if;
  update profiles set tutor_invites_ok = coalesce(p_invites_ok, tutor_invites_ok),
                      tutor_on = coalesce(p_tutor_on, tutor_on)
   where id = me;
  return (select jsonb_build_object('invites_ok', tutor_invites_ok, 'tutor_on', tutor_on) from profiles where id = me);
end $$;

-- ---------- tutor: prospects ----------
create or replace function public.pt_tutor_prospects()
returns setof jsonb language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'sign_in_required'; end if;
  if not exists (select 1 from profiles where id = me and tutor_on) then raise exception 'tutor_off'; end if;
  return query
    with met as (
      select distinct on (p.user_id) p.user_id, a.title, a.starts_at
        from activities a join participants p on p.activity_id = a.id
       where a.host_id = me and p.user_id <> me and p.status in ('joined','attended')
         and coalesce(a.status,'') <> 'cancelled'
         and a.starts_at <= now() and a.starts_at > now() - interval '90 days'
       order by p.user_id, a.starts_at desc)
    select pt_tutor_card(m.user_id) || jsonb_build_object(
             'session', m.title, 'met_at', m.starts_at,
             'status', (select t.status from tutor_students t where t.tutor = me and t.student = m.user_id))
      from met m join profiles pr on pr.id = m.user_id
     where pr.tutor_invites_ok and pr.adult_confirmed_at is not null
       and coalesce(trim(pr.display_name),'') <> ''
       and not pt_blocked_between(me, m.user_id)
     order by m.starts_at desc
     limit 200;
end $$;

-- ---------- tutor: invite ----------
create or replace function public.pt_tutor_invite(p_student uuid)
returns bigint language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); v_id bigint;
begin
  if me is null then raise exception 'sign_in_required'; end if;
  if not exists (select 1 from profiles where id = me and tutor_on and adult_confirmed_at is not null) then raise exception 'tutor_off'; end if;
  if pt_on_hold(me) then raise exception 'account_on_hold'; end if;
  if pt_blocked_between(me, p_student) then raise exception 'blocked_user'; end if;
  if not exists (select 1 from profiles where id = p_student and tutor_invites_ok and adult_confirmed_at is not null)
     or not pt_tutor_met(me, p_student) then raise exception 'tutor_not_prospect'; end if;
  if exists (select 1 from tutor_students where tutor = me and student = p_student) then raise exception 'tutor_already'; end if;
  if (select count(*) from tutor_students where tutor = me and started_by = 'tutor' and created_at > now() - interval '1 day') >= 20 then
    raise exception 'slow_down'; end if;
  insert into tutor_students(tutor, student, started_by) values (me, p_student, 'tutor') returning id into v_id;
  perform pt_notify(p_student, 'tutor_invite', null, 'tutor_invite:' || v_id::text, jsonb_build_object('from_user', me, 'link', v_id));
  return v_id;
end $$;

-- ---------- student: tutors I've met (hosts of my sessions who use Tutor Studio) ----------
create or replace function public.pt_tutor_hosts_met()
returns setof jsonb language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'sign_in_required'; end if;
  return query
    with met as (
      select distinct on (a.host_id) a.host_id, a.title, a.starts_at
        from activities a join participants p on p.activity_id = a.id
       where p.user_id = me and a.host_id <> me and p.status in ('joined','attended')
         and coalesce(a.status,'') <> 'cancelled'
         and a.starts_at <= now() and a.starts_at > now() - interval '90 days'
       order by a.host_id, a.starts_at desc)
    select pt_tutor_card(m.host_id) || jsonb_build_object('session', m.title, 'met_at', m.starts_at)
      from met m join profiles pr on pr.id = m.host_id
     where pr.tutor_on and pr.adult_confirmed_at is not null
       and not pt_blocked_between(me, m.host_id)
       and not exists (select 1 from tutor_students t where t.tutor = m.host_id and t.student = me and t.status in ('pending','active'))
     order by m.starts_at desc
     limit 50;
end $$;

-- note: the notification key carries the time, so asking again later notifies again
-- ---------- student: ask for lessons (agreeing to share at the same time) ----------
create or replace function public.pt_tutor_request(p_tutor uuid)
returns bigint language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); v_id bigint;
begin
  if me is null then raise exception 'sign_in_required'; end if;
  if not exists (select 1 from profiles where id = me and adult_confirmed_at is not null) then raise exception 'adult_required'; end if;
  if pt_on_hold(me) then raise exception 'account_on_hold'; end if;
  if pt_blocked_between(me, p_tutor) then raise exception 'blocked_user'; end if;
  if not exists (select 1 from profiles where id = p_tutor and tutor_on and adult_confirmed_at is not null)
     or not pt_tutor_met(p_tutor, me) then raise exception 'tutor_not_available'; end if;
  if exists (select 1 from tutor_students where tutor = p_tutor and student = me and status in ('pending','active')) then
    raise exception 'tutor_already'; end if;
  -- a student may ask again after an earlier link was declined or ended (a tutor can't re-invite)
  update tutor_students set status = 'pending', started_by = 'student', consent_at = now(), created_at = now(),
         answered_at = null, ended_at = null
   where tutor = p_tutor and student = me returning id into v_id;
  if v_id is null then
    insert into tutor_students(tutor, student, started_by, consent_at) values (p_tutor, me, 'student', now()) returning id into v_id;
  end if;
  perform pt_notify(p_tutor, 'tutor_request', null, 'tutor_request:' || v_id::text || ':' || extract(epoch from now())::bigint::text, jsonb_build_object('from_user', me, 'link', v_id));
  return v_id;
end $$;

-- ---------- answer a pending link (only the side that didn't start it) ----------
create or replace function public.pt_tutor_answer(p_id bigint, p_yes boolean)
returns text language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); r tutor_students; v_other uuid;
begin
  if me is null then raise exception 'sign_in_required'; end if;
  select * into r from tutor_students where id = p_id for update;
  if r.id is null or r.status <> 'pending' then raise exception 'tutor_not_pending'; end if;
  if not ((r.started_by = 'tutor' and r.student = me) or (r.started_by = 'student' and r.tutor = me)) then
    raise exception 'tutor_not_pending'; end if;
  if p_yes and pt_blocked_between(r.tutor, r.student) then raise exception 'blocked_user'; end if;
  update tutor_students
     set status = case when p_yes then 'active' else 'declined' end,
         answered_at = now(),
         consent_at = case when p_yes and r.started_by = 'tutor' then now() else consent_at end
   where id = p_id;
  v_other := case when me = r.tutor then r.student else r.tutor end;
  if p_yes then
    perform pt_notify(v_other, 'tutor_yes', null, 'tutor_yes:' || p_id::text || ':' || extract(epoch from now())::bigint::text,
                      jsonb_build_object('from_user', me, 'link', p_id, 'role', case when me = r.tutor then 'tutor' else 'student' end));
  end if;
  return case when p_yes then 'active' else 'declined' end;
end $$;

-- ---------- end a link (either side, anytime; also withdraws a pending one) ----------
create or replace function public.pt_tutor_end(p_id bigint)
returns void language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'sign_in_required'; end if;
  update tutor_students set status = 'ended', ended_at = now()
   where id = p_id and (tutor = me or student = me) and status in ('pending','active');
end $$;

-- ---------- my links (as tutor and as student) ----------
create or replace function public.pt_tutor_links()
returns setof jsonb language sql stable security definer set search_path = public as $$
  select pt_tutor_card(case when t.tutor = auth.uid() then t.student else t.tutor end) || jsonb_build_object(
           'id', t.id, 'role', case when t.tutor = auth.uid() then 'tutor' else 'student' end,
           'status', t.status, 'started_by', t.started_by, 'created_at', t.created_at, 'answered_at', t.answered_at)
    from tutor_students t
   where auth.uid() is not null and (t.tutor = auth.uid() or t.student = auth.uid())
     and t.status in ('pending','active')
     and not pt_blocked_between(t.tutor, t.student)
   order by t.status, t.created_at desc
   limit 300;
$$;

create or replace function public.pt_tutor_me()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('invites_ok', tutor_invites_ok, 'tutor_on', tutor_on, 'adult', adult_confirmed_at is not null)
    from profiles where id = auth.uid();
$$;

grant execute on function public.pt_tutor_set(boolean, boolean), public.pt_tutor_prospects(), public.pt_tutor_invite(uuid),
  public.pt_tutor_hosts_met(), public.pt_tutor_request(uuid), public.pt_tutor_answer(bigint, boolean),
  public.pt_tutor_end(bigint), public.pt_tutor_links(), public.pt_tutor_me() to authenticated;
revoke execute on function public.pt_tutor_set(boolean, boolean), public.pt_tutor_prospects(), public.pt_tutor_invite(uuid),
  public.pt_tutor_hosts_met(), public.pt_tutor_request(uuid), public.pt_tutor_answer(bigint, boolean),
  public.pt_tutor_end(bigint), public.pt_tutor_links(), public.pt_tutor_me() from anon, public;
revoke execute on function public.pt_tutor_met(uuid, uuid), public.pt_tutor_card(uuid) from anon, authenticated, public;
