-- =====================================================================
-- PonteTalk · 📒 Lesson Board: 🔗 Links & materials block
-- Run once in Supabase → SQL Editor, AFTER lesson_write.sql. Safe to run again.
-- The tutor can add up to 10 links to a lesson: outside web pages (https) or PonteShop resources
-- (public, or her own "only with the link" ones). They appear on the board and in each student's Desk › Lessons.
-- =====================================================================

alter table public.lesson_blocks drop constraint if exists lesson_blocks_kind_check;
alter table public.lesson_blocks add constraint lesson_blocks_kind_check check (kind in ('words','correction','grammar','phrase','next','note','question','link'));

create or replace function public.pt_block_clean(p_kind text, d jsonb)
returns jsonb language plpgsql immutable as $$
declare t text := '';
begin
  if p_kind = 'words' then
    return jsonb_build_object('items', coalesce((select jsonb_agg(jsonb_build_object('w', left(trim(x->>'w'),80), 'm', left(trim(coalesce(x->>'m','')),120), 'ex', nullif(left(trim(coalesce(x->>'ex','')),200),'')))
            from (select x from jsonb_array_elements(coalesce(d->'items','[]'::jsonb)) x limit 30) q where coalesce(trim(x->>'w'),'') <> ''), '[]'::jsonb));
  elsif p_kind = 'correction' then
    return jsonb_build_object('wrong', left(trim(coalesce(d->>'wrong','')),240), 'right', left(trim(coalesce(d->>'right','')),240), 'why', nullif(left(trim(coalesce(d->>'why','')),240),''));
  elsif p_kind = 'grammar' then
    return jsonb_build_object('title', left(trim(coalesce(d->>'title','')),80), 'body', left(trim(coalesce(d->>'body','')),1200));
  elsif p_kind = 'question' then
    return jsonb_build_object('text', left(trim(coalesce(d->>'text','')),300), 'answer', nullif(left(trim(coalesce(d->>'answer','')),800),''));
  elsif p_kind = 'link' then
    -- up to 10 links: an outside web page (https only) or a PonteShop resource (by its id)
    return jsonb_build_object('items', coalesce((select jsonb_agg(jsonb_build_object(
              't', left(trim(coalesce(x->>'t','')),120),
              'u', case when coalesce(x->>'shop','') = '' then left(trim(x->>'u'),500) end,
              'shop', nullif(left(regexp_replace(coalesce(x->>'shop',''),'[^A-Za-z0-9_-]','','g'),64),''),
              'k', nullif(left(regexp_replace(coalesce(x->>'k',''),'[^a-z_]','','g'),20),'')))
            from (select x from jsonb_array_elements(coalesce(d->'items','[]'::jsonb)) x limit 10) q
           where coalesce(x->>'shop','') <> '' or trim(coalesce(x->>'u','')) ~* '^https?://[^\s<>"]+$'), '[]'::jsonb));
  elsif p_kind = 'phrase' then
    return jsonb_build_object('text', left(trim(coalesce(d->>'text','')),200), 'meaning', nullif(left(trim(coalesce(d->>'meaning','')),200),''));
  else
    return jsonb_build_object('text', left(trim(coalesce(d->>'text','')),1200));
  end if;
end $$;
revoke execute on function public.pt_block_clean(text, jsonb) from anon, authenticated, public;
notify pgrst, 'reload schema';
