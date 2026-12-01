-- =====================================================================
-- PonteTalk · 🎓 Tutor Studio: real groups (classes)
-- Run once in Supabase → SQL Editor, AFTER the other tutor_*.sql files. Safe to run again.
--
-- A group = one of the tutor's classes: name, level (A1–C2), language and when it meets ("Tue 18:00").
-- Students are put in a group from a list (no more typing the name each time).
-- The group name is also kept on the student link (group_label), so the Teacher Board,
-- practice for a group and announcements to a group keep working as before.
-- Groups that already exist as typed names are turned into real groups automatically.
-- =====================================================================

create table if not exists public.tutor_groups (
  id          bigserial primary key,
  tutor       uuid not null references auth.users(id) on delete cascade,
  name        text not null check (char_length(name) between 1 and 40),
  level       text check (level is null or level in ('A1','A2','B1','B2','C1','C2')),
  lang        text check (lang is null or lang ~ '^[a-z]{2,3}$'),
  meets       text check (meets is null or char_length(meets) <= 40),
  created_at  timestamptz not null default now(),
  unique (tutor, name)
);
alter table public.tutor_groups enable row level security;   -- no policies: functions only
revoke all on public.tutor_groups from anon, authenticated;

alter table public.tutor_students add column if not exists group_id bigint references public.tutor_groups(id) on delete set null;

-- typed group names → real groups
insert into public.tutor_groups(tutor, name)
select distinct tutor, left(group_label,40) from public.tutor_students where group_label is not null
on conflict (tutor, name) do nothing;
update public.tutor_students s set group_id = g.id
  from public.tutor_groups g where g.tutor = s.tutor and g.name = s.group_label and s.group_id is null;

create or replace function public.pt_tutor_groups()
returns setof jsonb language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'sign_in_required'; end if;
  return query
    select jsonb_build_object('id', g.id, 'name', g.name, 'level', g.level, 'lang', g.lang, 'meets', g.meets, 'created_at', g.created_at,
             'students', (select count(*) from tutor_students s where s.group_id = g.id and s.status = 'active'))
      from tutor_groups g where g.tutor = me
     order by g.level nulls last, g.name
     limit 100;
end $$;

create or replace function public.pt_tutor_group_save(p_id bigint, p_name text, p_level text, p_lang text, p_meets text)
returns bigint language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); v_id bigint; v_old text; v_name text := nullif(left(trim(coalesce(p_name,'')),40),'');
begin
  if me is null then raise exception 'sign_in_required'; end if;
  if not exists (select 1 from profiles where id = me and tutor_on) then raise exception 'tutor_off'; end if;
  if v_name is null then raise exception 'group_name'; end if;
  if exists (select 1 from tutor_groups where tutor = me and name = v_name and id is distinct from p_id) then raise exception 'group_exists'; end if;
  if p_id is null then
    if (select count(*) from tutor_groups where tutor = me) >= 50 then raise exception 'slow_down'; end if;
    insert into tutor_groups(tutor, name, level, lang, meets)
    values (me, v_name, nullif(p_level,''), nullif(p_lang,''), nullif(left(trim(coalesce(p_meets,'')),40),''))
    returning id into v_id;
  else
    select name into v_old from tutor_groups where id = p_id and tutor = me;
    if v_old is null then raise exception 'not_found'; end if;
    update tutor_groups set name = v_name, level = nullif(p_level,''), lang = nullif(p_lang,''),
           meets = nullif(left(trim(coalesce(p_meets,'')),40),'')
     where id = p_id and tutor = me returning id into v_id;
    if v_old <> v_name then   -- keep the board, practice and announcements in step with the new name
      update tutor_students set group_label = v_name where group_id = v_id;
      update tutor_posts set group_label = v_name where tutor = me and group_label = v_old;
    end if;
  end if;
  return v_id;
end $$;

create or replace function public.pt_tutor_group_delete(p_id bigint)
returns void language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'sign_in_required'; end if;
  update tutor_students set group_id = null, group_label = null where group_id = p_id and tutor = me;
  delete from tutor_groups where id = p_id and tutor = me;
end $$;

-- put a student in a group (null = 1-to-1, no group)
create or replace function public.pt_tutor_set_group(p_link bigint, p_group bigint)
returns void language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); v_name text;
begin
  if me is null then raise exception 'sign_in_required'; end if;
  if p_group is not null then
    select name into v_name from tutor_groups where id = p_group and tutor = me;
    if v_name is null then raise exception 'not_found'; end if;
  end if;
  update tutor_students set group_id = p_group, group_label = v_name
   where id = p_link and tutor = me and status = 'active';
end $$;

grant execute on function public.pt_tutor_groups(), public.pt_tutor_group_save(bigint, text, text, text, text),
  public.pt_tutor_group_delete(bigint), public.pt_tutor_set_group(bigint, bigint) to authenticated;
revoke execute on function public.pt_tutor_groups(), public.pt_tutor_group_save(bigint, text, text, text, text),
  public.pt_tutor_group_delete(bigint), public.pt_tutor_set_group(bigint, bigint) from anon, public;
notify pgrst, 'reload schema';
