-- =====================================================================
-- PonteTalk · 📒 Lesson Board: 🛠️ Prep mode
-- Run once in Supabase → SQL Editor, AFTER lesson_live_bell.sql. Safe to run again.
-- Boards opened from the app start in PREP: only the tutor sees them (no bell, no "Live now",
-- the share link doesn't open for students). "Go live" makes them live and sends the bell once.
-- "Back to prep" hides a live board again (no second bell). Then "Finish & send" as before.
-- =====================================================================

alter table public.lesson_boards add column if not exists live_at timestamptz;
update public.lesson_boards set live_at = created_at where status <> 'prep' and live_at is null;
alter table public.lesson_boards drop constraint if exists lesson_boards_status_check;
alter table public.lesson_boards add constraint lesson_boards_status_check check (status in ('prep','live','published'));

-- create: the app passes p_prep = true (older callers keep the old behaviour: live right away)
drop function if exists public.pt_board_create(text, text, uuid, bigint, bigint);
create or replace function public.pt_board_create(p_title text, p_lang text, p_activity uuid default null, p_link bigint default null, p_group bigint default null, p_prep boolean default false)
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
  insert into lesson_boards(tutor, title, lang, activity_id, link_id, group_id, status, live_at)
  values (me, coalesce(v_title, 'Lesson'), nullif(p_lang,''), p_activity, p_link, p_group,
          case when p_prep then 'prep' else 'live' end, case when p_prep then null else now() end) returning id into v_id;
  return v_id;
end $$;
grant execute on function public.pt_board_create(text, text, uuid, bigint, bigint, boolean) to authenticated;
revoke execute on function public.pt_board_create(text, text, uuid, bigint, bigint, boolean) from anon, public;

-- Go live / Back to prep
create or replace function public.pt_board_live(p_board bigint, p_live boolean)
returns text language plpgsql security definer set search_path = public as $$
declare b lesson_boards;
begin
  select * into b from lesson_boards where id = p_board and tutor = auth.uid();
  if b.id is null then raise exception 'not_found'; end if;
  if b.status = 'published' then raise exception 'board_closed'; end if;
  if p_live then
    update lesson_boards set status = 'live', live_at = coalesce(live_at, now()), updated_at = now() where id = b.id and status = 'prep';
  else
    if exists (select 1 from lesson_writes where board_id = b.id and closes_at > now())
       or exists (select 1 from lesson_sprints where board_id = b.id and closes_at > now()) then raise exception 'board_busy'; end if;
    update lesson_boards set status = 'prep', updated_at = now() where id = b.id and status = 'live';
  end if;
  return (select status from lesson_boards where id = b.id);
end $$;
grant execute on function public.pt_board_live(bigint, boolean) to authenticated;
revoke execute on function public.pt_board_live(bigint, boolean) from anon, public;

-- the bell goes out when a board GOES live (insert as live, or prep → live). Max one per person per board.
create or replace function public.pt_board_live_notify()
returns trigger language plpgsql security definer set search_path = public as $$
declare u uuid;
begin
  if new.status <> 'live' or (tg_op = 'UPDATE' and old.status = 'live') then return new; end if;
  for u in select pt_board_people(new) loop
    continue when pt_blocked_between(new.tutor, u);
    perform pt_notify(u, 'board_live', new.activity_id, 'board_live:' || new.id::text || ':' || u::text,
                      jsonb_build_object('from_user', new.tutor, 'board', new.id, 'title', new.title));
  end loop;
  return new;
end $$;
revoke execute on function public.pt_board_live_notify() from anon, authenticated, public;
drop trigger if exists lesson_boards_live_notify on public.lesson_boards;
create trigger lesson_boards_live_notify after insert or update of status on public.lesson_boards
  for each row execute function public.pt_board_live_notify();

-- "Live now" counts from when it went live
create or replace function public.pt_my_live_boards()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', b.id, 'title', b.title, 'lang', b.lang,
           'tutor', jsonb_build_object('name', (select display_name from profiles where id = b.tutor)), 'since', coalesce(b.live_at, b.created_at))
         order by b.created_at desc), '[]'::jsonb)
    from lesson_boards b
   where b.status = 'live' and b.tutor <> auth.uid()
     and greatest(coalesce(b.live_at, b.created_at), coalesce(b.updated_at, b.created_at)) > now() - interval '12 hours'
     and auth.uid() in (select pt_board_people(b))
     and not pt_blocked_between(b.tutor, auth.uid());
$$;
notify pgrst, 'reload schema';
