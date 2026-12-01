-- =====================================================================
-- PonteTalk · 📒 Lesson Board: 📅 Move to a session
-- Run once in Supabase → SQL Editor, AFTER lesson_prep.sql. Safe to run again.
-- A tutor who opened a board for a group or a student can move it onto one of their
-- own sessions (no board yet, not cancelled, from 12 h ago up to 60 days ahead).
-- Everything on the board stays. If the board is already live, the people in the
-- session get the "board is live" bell right away (once per person per board).
-- =====================================================================

-- the sessions this board can move to
create or replace function public.pt_board_sessions(p_board bigint)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid(); b lesson_boards;
begin
  select * into b from lesson_boards where id = p_board and tutor = me;
  if b.id is null then raise exception 'not_found'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'title', a.title, 'starts_at', a.starts_at,
           'joined', (select count(*) from participants p where p.activity_id = a.id and p.status in ('joined','attended') and p.user_id <> me))
           order by a.starts_at)
    from activities a
   where a.host_id = me and coalesce(a.status,'') <> 'cancelled'
     and a.starts_at > now() - interval '12 hours' and a.starts_at < now() + interval '60 days'
     and not exists (select 1 from lesson_boards x where x.activity_id = a.id)), '[]'::jsonb);
end $$;
grant execute on function public.pt_board_sessions(bigint) to authenticated;
revoke execute on function public.pt_board_sessions(bigint) from anon, public;

-- move it
create or replace function public.pt_board_move(p_board bigint, p_activity uuid)
returns integer language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); b lesson_boards; u uuid;
begin
  if me is null then raise exception 'sign_in_required'; end if;
  select * into b from lesson_boards where id = p_board and tutor = me for update;
  if b.id is null then raise exception 'not_found'; end if;
  if b.status = 'published' then raise exception 'board_closed'; end if;
  if b.activity_id is not null then raise exception 'board_has_session'; end if;
  if not exists (select 1 from activities a where a.id = p_activity and a.host_id = me and coalesce(a.status,'') <> 'cancelled'
                  and a.starts_at > now() - interval '12 hours') then raise exception 'board_who'; end if;
  if exists (select 1 from lesson_boards x where x.activity_id = p_activity) then raise exception 'session_has_board'; end if;
  update lesson_boards set activity_id = p_activity, link_id = null, group_id = null, updated_at = now() where id = b.id
    returning * into b;
  if b.status = 'live' then
    for u in select pt_board_people(b) loop
      continue when pt_blocked_between(b.tutor, u);
      perform pt_notify(u, 'board_live', b.activity_id, 'board_live:' || b.id::text || ':' || u::text,
                        jsonb_build_object('from_user', b.tutor, 'board', b.id, 'title', b.title));
    end loop;
  end if;
  return (select count(*) from pt_board_people(b));
end $$;
grant execute on function public.pt_board_move(bigint, uuid) to authenticated;
revoke execute on function public.pt_board_move(bigint, uuid) from anon, public;

notify pgrst, 'reload schema';
