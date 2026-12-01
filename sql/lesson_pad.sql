-- =====================================================================
-- PonteTalk · 📒 Lesson Board: the always-visible whiteboard text
-- Run once in Supabase → SQL Editor, AFTER lesson_board.sql and lesson_hands.sql. Safe to run again.
-- The tutor types straight onto the whiteboard at the top of the board (max 6,000 characters).
-- People in the lesson see it live; after "Finish" it is part of each Notebook entry.
-- =====================================================================

alter table public.lesson_boards add column if not exists pad text check (pad is null or char_length(pad) <= 6000);

create or replace function public.pt_board_pad(p_board bigint, p_text text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'sign_in_required'; end if;
  update lesson_boards set pad = nullif(left(coalesce(p_text,''),6000),''), updated_at = now()
   where id = p_board and tutor = auth.uid();
  if not found then raise exception 'not_found'; end if;
end $$;

-- board + notebook now include the whiteboard text
create or replace function public.pt_board_pad_get(p_board bigint)
returns text language sql stable security definer set search_path = public as $$
  select b.pad from lesson_boards b where b.id = p_board and pt_board_can_see(b.id, auth.uid());
$$;

create or replace function public.pt_my_notebook_pads()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_object_agg(b.id::text, b.pad), '{}'::jsonb)
    from lesson_readers r join lesson_boards b on b.id = r.board_id
   where r.user_id = auth.uid() and b.pad is not null and not pt_blocked_between(b.tutor, auth.uid());
$$;

grant execute on function public.pt_board_pad(bigint, text), public.pt_board_pad_get(bigint), public.pt_my_notebook_pads() to authenticated;
revoke execute on function public.pt_board_pad(bigint, text), public.pt_board_pad_get(bigint), public.pt_my_notebook_pads() from anon, public;
notify pgrst, 'reload schema';
