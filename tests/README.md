# PonteTalk QA tests

Checks from the V1 roadmap (Testing rows). Each test cleans up after itself.

| File | Roadmap | What it checks | How to run |
| --- | --- | --- | --- |
| `qa01_timezones.sql` | QA-01 | Times saved in UTC, Berlin ↔ New York in the weeks the clocks change, "fits my free time", clock-change night, host's own clock | Supabase → SQL Editor → paste → Run |
| `qa01_timezones_app.py` | QA-01 | The app as a phone in Berlin and in New York: session times, "host's time" line, calendar file, Google and Outlook links | `python3 -m http.server 8765 &` then `python3 tests/qa01_timezones_app.py` |
| `qa02_last_seat.py` | QA-02 | 20 rounds of 2 and then 5 people pressing Join on the last seat at the same instant: exactly one gets it, the rest go to the waitlist | needs a direct database connection: `DATABASE_URL="postgresql://…" python3 tests/qa02_last_seat.py` (cleans up after itself) |
| `qa03_waitlist.sql` | QA-03 | Waitlist positions, seat offer for 30 min, expired offer passes on, accept in time = seat, late accept = no seat, never more people than seats, leaving the waitlist | Supabase → SQL Editor → paste → Run |
| `qa04_strikes.sql` | QA-04 | No-show = 1, late cancel = ½, monthly free pass, 60-day expiry, host-cancelled sessions don't count, 7-day and 30-day blocks, warn-only vs blocks on, block end | Supabase → SQL Editor → paste → Run |
| `qa05_permissions.sql` | QA-05 | Signed out / not 18+ / host / blocked / removed can't join; only the host approves, pauses and resets; outsiders can't see the room; members can't change seats, other sessions or settings directly | Supabase → SQL Editor → paste → Run |

The SQL tests create test users and sessions inside the test, then undo everything at the end, so nothing stays in the database and no emails go out. The result is a table with ✅ / ❌ per check.

| `trust_fixes.sql` | QA-04/05 | Sessions across midnight fit free times; host late cancel = ½ strike (guests none); host removes a person, seat passes on, removed person can't rejoin | Supabase → SQL Editor, after `sql/trust_fixes.sql` |

The midnight limit QA-01 found is fixed by `sql/trust_fixes.sql`.

| `vocab_duel.sql` | VC-03 | Start a duel, play once, scores hidden until you play, impossible times refused, bell for the starter, a third person or someone blocked can't join, links end after 7 days | Supabase → SQL Editor, after `sql/vocab_duel.sql` |
| `bridge_league.sql` | Bridge Builder | Weekly league: only people who joined count, max 60 XP per send and 5,000 per week, board order and own place, blocked people hidden, leaving hides you, new week starts at 0 | Supabase → SQL Editor, after `sql/bridge_league.sql` |
| `new_member_bell.sql` | Admin | New sign-up: every admin gets a bell (bell only, no email), shows the email, nobody else is told | Supabase → SQL Editor, after `sql/new_member_bell.sql` |
| `tutor_connect.sql` | Tutor Studio 1 | Opt-in prospects only, one invite per person, nothing active before the student agrees, request lessons, leave anytime, blocked hidden | Supabase → SQL Editor, after `sql/tutor_connect.sql` |
| `tutor_board.sql` | Tutor Studio 2 | Teacher Board shows only active students who agreed, last 7 days, topics, mistakes, language filter, group label; other tutors and students see nothing; data disappears when the student leaves | Supabase → SQL Editor, after `sql/tutor_board.sql` |
| `tutor_assign.sql` | Tutor Studio 3 | Only active students who agreed get tasks, bell, past due refused, progress counts only new answers on that topic + language and stops at the goal, Easy read ticked off by hand, cancel, other tutors blocked, tasks vanish when the student leaves | Supabase → SQL Editor, after `sql/tutor_assign.sql` |
| `tutor_engage.sql` | Tutor Studio 4 | Nudge only active students who agreed, once a week; announcements to a group or all, empty refused, pending sees nothing, other tutors blocked, delete, nothing after leaving | Supabase → SQL Editor, after `sql/tutor_engage.sql` |
| `tutor_profile.sql` | Tutor Studio · profile | Only tutors save; input cleaned; hidden until public (tutor can preview); only upcoming public sessions shown; request only after joining a session; blocked / Studio off / signed-out see nothing | Supabase → SQL Editor, after `sql/tutor_profile.sql` |
| `tutor_apply.sql` | Tutor Studio · apply | Studio needs approval; short application refused; admin bell; only admins list/decide; approve switches Studio on + bell; 7-day wait after a no; note visible; Prospects reach numbers | Supabase → SQL Editor, after `sql/tutor_apply.sql` |
| `tutor_groups.sql` | Tutor Studio · groups | Groups with level/language/time, unique names, bad level refused, pick students into a group, rename keeps students + announcements, other tutors blocked, 1-to-1, delete keeps students | Supabase → SQL Editor, after `sql/tutor_groups.sql` |
| `lesson_board.sql` | Lesson Board 1 | Only the host tutor opens a session board, one per session, blocks cleaned, people in the session see it live, students can't edit, outsiders see nothing, Finish → notebooks + My words without duplicates + bells, star, late joiners don't get it | Supabase → SQL Editor, after `sql/lesson_board.sql` |
| `lesson_hands.sql` | Lesson Board 2 | Only people in the lesson raise hands, max 3 waiting, hidden until approved, students can't see the queue or approve, approved shows with name, tutor answers, student sees statuses, closed after Finish, question in Notebook | Supabase → SQL Editor, after `sql/lesson_hands.sql` |
| `lesson_pad.sql` | Lesson Board · Whiteboard | People in the lesson see the whiteboard live, students can't write on it, outsiders see nothing, it's in the Notebook after Finish | Supabase → SQL Editor, after `sql/lesson_pad.sql` |
| `lesson_write.sql` | Lesson Board 3 · ⏱️ Write-along | Only the tutor starts one, max 5 min, one at a time, answers hidden from everyone (tutor too) until the end, outsiders can't answer, no answers after the end, anonymous hides names, only the tutor marks, hidden answers stay out for classmates, corrections reach the student's Notebook, nothing new after Finish | Supabase → SQL Editor, after `sql/lesson_write.sql` |
| `lesson_links.sql` | Lesson Board · 🔗 Links | Tutor adds web links + PonteShop resources, unsafe links (javascript:, ftp:) dropped, max 10 per block, students can't add links, students see them live | Supabase → SQL Editor, after `sql/lesson_links.sql` |
| `tutor_battle.sql` | ⚔️ Battle of the classes | Only tutors start one, needs 2+ of your own groups with students, everyone notified, max 14 days, fair average score, only right answers in that game during the battle count, students see their group + own count, no other students' names, outsiders see nothing, only the owner can stop it, stopped battles disappear | Supabase → SQL Editor, after `sql/tutor_battle.sql` |
