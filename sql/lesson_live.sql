-- =====================================================================
-- PonteTalk · 📒 Lesson Board: 🔴 "Live now" for students
-- Run once in Supabase → SQL Editor, AFTER lesson_board.sql. Safe to run again.
-- Lists the LIVE boards I'm part of (session, group or 1-to-1), so the app can show a "Live now" button.
-- Boards with no activity for 12 hours are left out (a tutor forgot to tap Finish).
-- =====================================================================

create or replace function public.pt_my_live_boards()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', b.id, 'title', b.title, 'lang', b.lang,
           'tutor', jsonb_build_object('name', (select display_name from profiles where id = b.tutor)), 'since', b.created_at)
         order by b.created_at desc), '[]'::jsonb)
    from lesson_boards b
   where b.status = 'live' and b.tutor <> auth.uid()
     and greatest(b.created_at, coalesce(b.updated_at, b.created_at)) > now() - interval '12 hours'
     and auth.uid() in (select pt_board_people(b))
     and not pt_blocked_between(b.tutor, auth.uid());
$$;
grant execute on function public.pt_my_live_boards() to authenticated;
revoke execute on function public.pt_my_live_boards() from anon, public;
notify pgrst, 'reload schema';
