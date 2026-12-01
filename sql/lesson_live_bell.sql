-- =====================================================================
-- PonteTalk · 📒 Lesson Board: 🔔 bell notification when a board goes live
-- Run once in Supabase → SQL Editor, AFTER lesson_live.sql. Safe to run again.
-- When a tutor opens a lesson board, everyone in that lesson (session, group or 1-to-1 student)
-- gets one notification: "<tutor> opened the lesson board … Tap to join." Max one per person per board.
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
               'tutor_invite','tutor_request','tutor_yes','tutor_task','tutor_nudge','tutor_post','tutor_apply','tutor_decided','board_new','battle_new','board_live']
      || coalesce((select array_agg(distinct kind) from public.notifications where kind is not null), '{}')) k where k <> '') into ks;
  alter table public.notifications drop constraint if exists notifications_kind_check;
  execute format('alter table public.notifications add constraint notifications_kind_check check (kind = any (%L::text[]))', ks);
end $$;

create or replace function public.pt_board_live_notify()
returns trigger language plpgsql security definer set search_path = public as $$
declare u uuid;
begin
  if new.status <> 'live' then return new; end if;
  for u in select pt_board_people(new) loop
    continue when pt_blocked_between(new.tutor, u);
    perform pt_notify(u, 'board_live', new.activity_id, 'board_live:' || new.id::text || ':' || u::text,
                      jsonb_build_object('from_user', new.tutor, 'board', new.id, 'title', new.title));
  end loop;
  return new;
end $$;
revoke execute on function public.pt_board_live_notify() from anon, authenticated, public;

drop trigger if exists lesson_boards_live_notify on public.lesson_boards;
create trigger lesson_boards_live_notify after insert on public.lesson_boards
  for each row execute function public.pt_board_live_notify();
notify pgrst, 'reload schema';
