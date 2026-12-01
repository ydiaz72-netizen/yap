-- =====================================================================
-- PonteTalk · 🎓 Tutor Studio, step 4: Engage (nudges + class announcements)
-- Run once in Supabase → SQL Editor, AFTER tutor_connect, tutor_board and tutor_assign. Safe to run again.
--
--   🔔 Nudge: a friendly, fixed reminder to practise. Max once a week per student.
--   📣 Announcement: a short message (max 500 characters) to all students or one group.
--      Students see it on Home for 14 days and get a bell. Tutors can delete it. Max 5 a day.
-- Only for ACTIVE students who AGREED. Nothing for blocked people.
-- =====================================================================

alter table public.tutor_students add column if not exists nudged_at timestamptz;

create table if not exists public.tutor_posts (
  id          bigserial primary key,
  tutor       uuid not null references auth.users(id) on delete cascade,
  group_label text,                       -- null = all my students
  body        text not null check (char_length(body) between 1 and 500),
  created_at  timestamptz not null default now(),
  deleted_at  timestamptz
);
create index if not exists tutor_posts_tutor on public.tutor_posts (tutor, created_at desc);
alter table public.tutor_posts enable row level security;   -- no policies: functions only
revoke all on public.tutor_posts from anon, authenticated;

-- ---------- 🔔 nudge ----------
create or replace function public.pt_tutor_nudge(p_links bigint[])
returns jsonb language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); r record; sent int := 0;
begin
  if me is null then raise exception 'sign_in_required'; end if;
  if not exists (select 1 from profiles where id = me and tutor_on) then raise exception 'tutor_off'; end if;
  if pt_on_hold(me) then raise exception 'account_on_hold'; end if;
  for r in select t.* from tutor_students t
            where t.id = any(coalesce(p_links[1:60], '{}')) and t.tutor = me and t.status = 'active' and t.consent_at is not null
              and (t.nudged_at is null or t.nudged_at < now() - interval '7 days')
              and not pt_blocked_between(me, t.student) loop
    update tutor_students set nudged_at = now() where id = r.id;
    perform pt_notify(r.student, 'tutor_nudge', null, 'tutor_nudge:' || r.id::text || ':' || extract(epoch from now())::bigint::text,
                      jsonb_build_object('from_user', me));
    sent := sent + 1;
  end loop;
  return jsonb_build_object('sent', sent, 'skipped', coalesce(cardinality(p_links),0) - sent);
end $$;

-- ---------- 📣 announcements ----------
create or replace function public.pt_tutor_post(p_group text, p_body text)
returns int language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); v_id bigint; n int := 0; r record;
  g text := nullif(left(trim(coalesce(p_group,'')),40),''); b text := nullif(left(trim(coalesce(p_body,'')),500),'');
begin
  if me is null then raise exception 'sign_in_required'; end if;
  if not exists (select 1 from profiles where id = me and tutor_on) then raise exception 'tutor_off'; end if;
  if pt_on_hold(me) then raise exception 'account_on_hold'; end if;
  if b is null then raise exception 'post_empty'; end if;
  if (select count(*) from tutor_posts where tutor = me and created_at > now() - interval '1 day') >= 5 then raise exception 'slow_down'; end if;
  insert into tutor_posts(tutor, group_label, body) values (me, g, b) returning id into v_id;
  for r in select t.student from tutor_students t
            where t.tutor = me and t.status = 'active' and t.consent_at is not null
              and (g is null or t.group_label = g) and not pt_blocked_between(me, t.student) loop
    perform pt_notify(r.student, 'tutor_post', null, 'tutor_post:' || v_id::text,
                      jsonb_build_object('from_user', me, 'post', v_id, 'text', left(b, 90)));
    n := n + 1;
  end loop;
  return n;
end $$;

create or replace function public.pt_tutor_post_delete(p_id bigint)
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'sign_in_required'; end if;
  update tutor_posts set deleted_at = now() where id = p_id and tutor = auth.uid() and deleted_at is null;
end $$;

-- tutor: nudge times + my announcements of the last 30 days
create or replace function public.pt_tutor_engage()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'sign_in_required'; end if;
  return jsonb_build_object(
    'nudged', coalesce((select jsonb_object_agg(t.id::text, t.nudged_at) from tutor_students t
                         where t.tutor = me and t.status = 'active' and t.nudged_at is not null), '{}'::jsonb),
    'posts', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'group', p.group_label, 'body', p.body, 'at', p.created_at) order by p.created_at desc)
                        from (select * from tutor_posts where tutor = me and deleted_at is null and created_at > now() - interval '30 days'
                               order by created_at desc limit 20) p), '[]'::jsonb));
end $$;

-- student: announcements of the last 14 days from my tutors
create or replace function public.pt_my_posts()
returns setof jsonb language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then return; end if;
  return query
    select jsonb_build_object('id', p.id, 'body', p.body, 'at', p.created_at, 'tutor', pt_tutor_card(p.tutor))
      from tutor_posts p join tutor_students t on t.tutor = p.tutor and t.student = me
     where t.status = 'active' and t.consent_at is not null and p.deleted_at is null
       and (p.group_label is null or p.group_label = t.group_label)
       and p.created_at > now() - interval '14 days'
       and p.created_at >= coalesce(t.answered_at, t.created_at) - interval '1 day'
       and not pt_blocked_between(p.tutor, me)
     order by p.created_at desc
     limit 10;
end $$;

grant execute on function public.pt_tutor_nudge(bigint[]), public.pt_tutor_post(text, text), public.pt_tutor_post_delete(bigint),
  public.pt_tutor_engage(), public.pt_my_posts() to authenticated;
revoke execute on function public.pt_tutor_nudge(bigint[]), public.pt_tutor_post(text, text), public.pt_tutor_post_delete(bigint),
  public.pt_tutor_engage(), public.pt_my_posts() from anon, public;
notify pgrst, 'reload schema';
