-- =====================================================================
-- PonteTalk · 🎓 Tutor Studio: apply → admin approves
-- Run once in Supabase → SQL Editor, AFTER the other tutor_*.sql files. Safe to run again.
--
--  * Tutor Studio can only be switched on after an admin approves the application.
--    (Anyone who already has it on is approved automatically.)
--  * Admins get a bell for every new application and decide in Profile › 🛠 Admin › Tutor applications.
--  * The person gets a bell with the decision. After a "no", they can apply again after 7 days.
--  * Also: adds every Tutor Studio bell kind to the notifications list (needed for invites, tasks, nudges…),
--    and a small "reach" number for the Prospects page.
-- =====================================================================

-- 1) allow the tutor notification kinds (keeps every kind that already exists)
do $$
declare ks text[];
begin
  select array(
    select k from unnest(array['seat_offer','join_request','approved','declined','cancelled','reminder_24h','reminder_15m',
      'new_joiner','changed','invited','chat','report','session_match','reschedule','reminder_prep','word_fixed',
      'echo_new','echo_result','duel_done','new_member',
      'tutor_invite','tutor_request','tutor_yes','tutor_task','tutor_nudge','tutor_post','tutor_apply','tutor_decided']) k
    union
    select distinct kind from public.notifications where kind is not null
  ) into ks;
  alter table public.notifications drop constraint if exists notifications_kind_check;
  execute format('alter table public.notifications add constraint notifications_kind_check check (kind = any (%L::text[]))', ks);
end $$;

-- 2) applications
create table if not exists public.tutor_applications (
  user_id     uuid primary key references auth.users(id) on delete cascade,
  about       text not null check (char_length(about) between 20 and 800),
  teaches     text[] not null default '{}',
  status      text not null default 'pending' check (status in ('pending','approved','declined')),
  created_at  timestamptz not null default now(),
  decided_at  timestamptz,
  decided_by  uuid,
  note        text check (note is null or char_length(note) <= 300)
);
alter table public.tutor_applications enable row level security;   -- no policies: functions only
revoke all on public.tutor_applications from anon, authenticated;

-- people who already use Tutor Studio keep it
insert into public.tutor_applications(user_id, about, status, decided_at)
select id, 'Approved automatically (used Tutor Studio before applications started).', 'approved', now()
  from public.profiles where tutor_on
on conflict (user_id) do nothing;

create or replace function public.pt_is_tutor_admin()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from admins where user_id = auth.uid());
$$;

-- 3) switching Studio on now needs an approved application
create or replace function public.pt_tutor_set(p_invites_ok boolean default null, p_tutor_on boolean default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'sign_in_required'; end if;
  if p_tutor_on and not pt_is_tutor_admin()
     and not exists (select 1 from tutor_applications where user_id = me and status = 'approved') then
    raise exception 'tutor_not_approved';
  end if;
  update profiles set tutor_invites_ok = coalesce(p_invites_ok, tutor_invites_ok),
                      tutor_on = coalesce(p_tutor_on, tutor_on)
   where id = me;
  return (select jsonb_build_object('invites_ok', tutor_invites_ok, 'tutor_on', tutor_on) from profiles where id = me);
end $$;

create or replace function public.pt_tutor_me()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('invites_ok', p.tutor_invites_ok, 'tutor_on', p.tutor_on, 'adult', p.adult_confirmed_at is not null,
           'app', (select jsonb_build_object('status', a.status, 'created_at', a.created_at, 'decided_at', a.decided_at, 'note', a.note,
                                             'about', a.about, 'teaches', to_jsonb(a.teaches))
                     from tutor_applications a where a.user_id = p.id),
           'admin', pt_is_tutor_admin())
    from profiles p where p.id = auth.uid();
$$;

create or replace function public.pt_tutor_apply(p_about text, p_teaches text[])
returns text language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); a tutor_applications; v text := trim(coalesce(p_about,'')); r record;
begin
  if me is null then raise exception 'sign_in_required'; end if;
  if not exists (select 1 from profiles where id = me and adult_confirmed_at is not null) then raise exception 'adult_required'; end if;
  if pt_on_hold(me) then raise exception 'account_on_hold'; end if;
  if char_length(v) < 20 then raise exception 'tutor_apply_short'; end if;
  select * into a from tutor_applications where user_id = me;
  if a.status = 'approved' then return 'approved'; end if;
  if a.status = 'pending' then return 'pending'; end if;
  if a.status = 'declined' and a.decided_at > now() - interval '7 days' then raise exception 'tutor_apply_wait'; end if;
  insert into tutor_applications(user_id, about, teaches, status, created_at)
  values (me, left(v,800), coalesce((select array_agg(distinct left(x,8)) from unnest(p_teaches[1:12]) x where x ~ '^[a-z]{2,3}$'), '{}'), 'pending', now())
  on conflict (user_id) do update set about = excluded.about, teaches = excluded.teaches, status = 'pending',
    created_at = now(), decided_at = null, decided_by = null, note = null;
  for r in select user_id from admins where user_id <> me loop
    perform pt_notify(r.user_id, 'tutor_apply', null, 'tutor_apply:' || me::text || ':' || extract(epoch from now())::bigint::text,
                      jsonb_build_object('from_user', me));
  end loop;
  return 'pending';
end $$;

-- 4) admin side
create or replace function public.pt_admin_tutor_apps()
returns setof jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not pt_is_tutor_admin() then raise exception 'not_admin'; end if;
  return query
    select pt_tutor_card(a.user_id) || jsonb_build_object(
        'about', a.about, 'teaches', to_jsonb(a.teaches), 'status', a.status, 'created_at', a.created_at,
        'decided_at', a.decided_at, 'note', a.note, 'email', u.email, 'member_since', u.created_at,
        'hosted', (select count(*) from activities x where x.host_id = a.user_id and coalesce(x.status,'') <> 'cancelled' and x.starts_at <= now()))
      from tutor_applications a join auth.users u on u.id = a.user_id
     where a.status = 'pending' or a.decided_at > now() - interval '30 days'
     order by (a.status = 'pending') desc, a.created_at desc
     limit 200;
end $$;

create or replace function public.pt_admin_tutor_count()
returns int language sql stable security definer set search_path = public as $$
  select case when pt_is_tutor_admin() then (select count(*)::int from tutor_applications where status = 'pending') else 0 end;
$$;

create or replace function public.pt_admin_tutor_decide(p_user uuid, p_yes boolean, p_note text default null)
returns void language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if not pt_is_tutor_admin() then raise exception 'not_admin'; end if;
  update tutor_applications set status = case when p_yes then 'approved' else 'declined' end,
         decided_at = now(), decided_by = me, note = nullif(left(trim(coalesce(p_note,'')),300),'')
   where user_id = p_user;
  if not found then raise exception 'not_found'; end if;
  update profiles set tutor_on = p_yes where id = p_user;
  perform pt_notify(p_user, 'tutor_decided', null, 'tutor_decided:' || p_user::text || ':' || extract(epoch from now())::bigint::text,
                    jsonb_build_object('from_user', me, 'yes', p_yes));
end $$;

-- 5) Prospects page: how many people joined my sessions (90 days) and how many allow invitations
create or replace function public.pt_tutor_reach()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'sign_in_required'; end if;
  return (with met as (
      select distinct p.user_id from activities a join participants p on p.activity_id = a.id
       where a.host_id = me and p.user_id <> me and p.status in ('joined','attended')
         and coalesce(a.status,'') <> 'cancelled' and a.starts_at <= now() and a.starts_at > now() - interval '90 days')
    select jsonb_build_object(
      'sessions', (select count(*) from activities a where a.host_id = me and coalesce(a.status,'') <> 'cancelled'
                     and a.starts_at <= now() and a.starts_at > now() - interval '90 days'),
      'people', (select count(*) from met),
      'open', (select count(*) from met join profiles pr on pr.id = met.user_id where pr.tutor_invites_ok)));
end $$;

grant execute on function public.pt_tutor_apply(text, text[]), public.pt_admin_tutor_apps(), public.pt_admin_tutor_count(),
  public.pt_admin_tutor_decide(uuid, boolean, text), public.pt_tutor_reach(), public.pt_is_tutor_admin() to authenticated;
revoke execute on function public.pt_tutor_apply(text, text[]), public.pt_admin_tutor_apps(), public.pt_admin_tutor_count(),
  public.pt_admin_tutor_decide(uuid, boolean, text), public.pt_tutor_reach(), public.pt_is_tutor_admin() from anon, public;
notify pgrst, 'reload schema';
