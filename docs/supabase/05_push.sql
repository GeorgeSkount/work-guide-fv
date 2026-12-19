-- =====================================================================
-- BT Energy · Supabase · 05: ειδοποιήσεις στο κινητό (push, v0.10)
-- Check-in, check-out, νέες παραγγελίες, πρόγραμμα, και το σημερινό πρόγραμμα
-- στις 08:00 ώρα Ελλάδας τις καθημερινές, ακόμη κι όταν το app είναι κλειστό.
-- Τρέχει μία φορά μετά το 04: SQL Editor → New query → Run.
-- Αν ξανατρέξει, δεν χαλάει τίποτα και δεν σβήνει δεδομένα.
-- Μαζί του χρειάζεται η Edge Function «push» (docs/supabase/functions/push/index.ts).
-- Κανένα κλειδί δεν περνά από τα χέρια σου: τα κλειδιά των ειδοποιήσεων τα φτιάχνει
-- η function την πρώτη φορά και τα κρατά εδώ, σε πίνακα που δεν βλέπει κανένας χρήστης.
-- =====================================================================

-- 1. Δύο εργαλεία του Supabase: αιτήματα από τη βάση προς τη function (pg_net) και ωράριο (pg_cron).
do $$ begin
  begin create extension if not exists pg_net with schema extensions; exception when others then raise notice 'pg_net: %', sqlerrm; end;
  begin create extension if not exists pg_cron with schema pg_catalog; exception when others then raise notice 'pg_cron: %', sqlerrm; end;
end $$;

-- 2. Κλειδιά και διεύθυνση της function: μία γραμμή. Το token το βγάζει η βάση μόνη της
--    και το ξέρουν μόνο η βάση και η function.
create table if not exists public.push_keys (
  id          int primary key default 1 check (id = 1),
  token       text not null default replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''),
  fn_url      text not null default 'https://zdzmzgvszrnildtfbzsz.supabase.co/functions/v1/push',
  api_key     text not null default 'sb_publishable_3fywh3kRA_SccnyJrGdzIw_28Y0Cu84',
  public_key  text,
  private_jwk jsonb,
  subject     text not null default 'https://georgeskount.github.io/work-guide-fv/',
  created_at  timestamptz not null default now()
);
insert into public.push_keys (id) values (1) on conflict (id) do nothing;
alter table public.push_keys enable row level security;
revoke all on public.push_keys from public, anon, authenticated;

-- 3. Οι συσκευές που δέχονται ειδοποιήσεις. Τις γράφει η function· ο καθένας βλέπει και σβήνει μόνο τις δικές του.
create table if not exists public.push_subs (
  id         bigint generated always as identity primary key,
  user_id    uuid not null references public.profiles(id) on delete cascade,
  endpoint   text not null unique check (endpoint ~ '^https://' and char_length(endpoint) <= 1000),
  p256dh     text not null check (char_length(p256dh) between 80 and 100),
  auth       text not null check (char_length(auth) between 16 and 30),
  label      text not null default '' check (char_length(label) <= 60),
  fails      int not null default 0,
  last_ok_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists push_subs_user on public.push_subs(user_id);
alter table public.push_subs enable row level security;
revoke all on public.push_subs from public, anon, authenticated;
grant select (id, label, last_ok_at, created_at, updated_at, endpoint, user_id), delete on public.push_subs to authenticated;
drop policy if exists push_subs_own_select on public.push_subs;
create policy push_subs_own_select on public.push_subs for select to authenticated using (user_id = auth.uid());
drop policy if exists push_subs_own_delete on public.push_subs;
create policy push_subs_own_delete on public.push_subs for delete to authenticated using (user_id = auth.uid());

-- 4. Τι θέλει να του έρχεται ο καθένας: όλα ανοιχτά από την αρχή. id = ο χρήστης.
create table if not exists public.push_prefs (
  id         uuid primary key default auth.uid() references public.profiles(id) on delete cascade,
  checkin    boolean not null default true,
  checkout   boolean not null default true,
  orders     boolean not null default true,
  plans      boolean not null default true,
  morning    boolean not null default true,
  updated_at timestamptz not null default now()
);
alter table public.push_prefs enable row level security;
revoke all on public.push_prefs from public, anon, authenticated;
grant select, insert, update on public.push_prefs to authenticated;
drop policy if exists push_prefs_own on public.push_prefs;
create policy push_prefs_own on public.push_prefs for all to authenticated
  using (id = auth.uid() and public.is_member()) with check (id = auth.uid() and public.is_member());

-- 5. Ό,τι στάλθηκε, για να μη φύγει ποτέ η ίδια ειδοποίηση δύο φορές.
create table if not exists public.push_sent (
  key text primary key check (char_length(key) <= 200),
  at  timestamptz not null default now()
);
alter table public.push_sent enable row level security;
revoke all on public.push_sent from public, anon, authenticated;

-- 6. Βοηθητικά: σύντομο όνομα («Γιώργος Σ.»), μέρα («Σήμερα», «Αύριο», «Τρί 22/12»), ώρα Ελλάδας.
create or replace function public.push_nm(u uuid) returns text
language sql stable security definer set search_path = public as $$
  select coalesce((select nullif(btrim(p.first_name || case when p.last_name <> '' then ' ' || left(p.last_name, 1) || '.' else '' end), '')
                          from public.profiles p where p.id = u),
                  (select split_part(p.email, '@', 1) from public.profiles p where p.id = u), 'μέλος');
$$;
create or replace function public.push_names(ppl jsonb, viewer uuid) returns text
language sql stable security definer set search_path = public as $$
  select string_agg(case when x = viewer::text then 'εσύ' else public.push_nm(x::uuid) end, ', ' order by o)
    from jsonb_array_elements_text(case when jsonb_typeof(ppl) = 'array' then ppl else '[]'::jsonb end) with ordinality t(x, o)
   where x ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
$$;
create or replace function public.push_day(d date) returns text
language sql stable as $$
  select case d - (now() at time zone 'Europe/Athens')::date when 0 then 'Σήμερα' when 1 then 'Αύριο'
    else (array['Κυρ','Δευ','Τρί','Τετ','Πέμ','Παρ','Σάβ'])[extract(dow from d)::int + 1] || ' ' || to_char(d, 'FMDD/FMMM') end;
$$;
create or replace function public.push_hm(t timestamptz) returns text
language sql stable as $$ select to_char(t at time zone 'Europe/Athens', 'HH24:MI') $$;

-- Οι συσκευές που πρέπει να ειδοποιηθούν: ενεργά μέλη, όχι αυτός που έκανε την κίνηση,
-- και μόνο όσοι δεν έκλεισαν αυτό το είδος ειδοποίησης.
create or replace function public.push_to(actor uuid, pref text)
returns table (uid uuid, sid bigint, endpoint text, p256dh text, auth text)
language sql stable security definer set search_path = public as $$
  select s.user_id, s.id, s.endpoint, s.p256dh, s.auth
    from public.push_subs s
    join public.profiles p on p.id = s.user_id and p.active
    left join public.push_prefs f on f.id = s.user_id
   where s.user_id is distinct from actor
     and coalesce((to_jsonb(f) ->> pref)::boolean, true)
   order by s.user_id, s.id;
$$;

-- 7. Η καρδιά: από ένα γεγονός βγάζει τι θα σταλεί σε ποια συσκευή.
--    Ομαδοποιεί (check-in τριών ατόμων = μία ειδοποίηση), δεν ξαναστέλνει, και αγνοεί παλιά
--    γεγονότα (π.χ. τη μεταφορά παλιών δεδομένων), ώστε να μη γεμίσουν τα κινητά.
create or replace function public.push_job(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  op text := p ->> 'op';  t text := p ->> 't';
  loc timestamp := now() at time zone 'Europe/Athens';
  td date := (now() at time zone 'Europe/Athens')::date;
  res jsonb := '[]'::jsonb;
  r record; g record; s record;
  actor uuid; lead text; n int; pid text; pname text; title text; body text; extra text; url text := '#home'; tag text; pref text; ttl int := 21600;
begin
  if op = 'test' then
    for s in select x.id as sid, x.endpoint, x.p256dh, x.auth from public.push_subs x
              where x.user_id = (p ->> 'uid')::uuid and (p ->> 'endpoint' is null or x.endpoint = p ->> 'endpoint') loop
      res := res || jsonb_build_object('sid', s.sid, 'endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth, 'ttl', 600,
        'title', 'BT Energy', 'body', 'Οι ειδοποιήσεις δουλεύουν σε αυτή τη συσκευή.', 'url', '#profil', 'tag', 'test');
    end loop;
    return res;
  end if;

  if op = 'morning' then
    delete from public.push_sent where at < now() - interval '45 days';
    if not coalesce((p ->> 'force')::boolean, false) and (extract(isodow from loc) > 5 or extract(hour from loc) <> 8) then return res; end if;
    if not exists (select 1 from public.plans where day = td and deleted_at is null) then return res; end if;
    for g in select distinct x.uid from public.push_to(null, 'morning') x loop
      insert into public.push_sent (key) values ('am:' || td || ':' || g.uid) on conflict do nothing;
      continue when not found;
      select string_agg(coalesce(pr.name, nullif(pl.note, ''), 'Χωρίς έργο') || coalesce(' ' || pl.at_time, ''), ', ' order by pl.at_time nulls last, pl.created_at)
        into extra from public.plans pl left join public.projects pr on pr.id = pl.project_id
       where pl.day = td and pl.deleted_at is null and pl.people ? g.uid::text;
      if extra is not null then
        select count(*) into n from public.plans pl where pl.day = td and pl.deleted_at is null and not pl.people ? g.uid::text;
        body := 'Εσύ: ' || extra || case when n > 0 then ' · η υπόλοιπη ομάδα: ' || n || case when n = 1 then ' δουλειά' else ' δουλειές' end else '' end;
      else
        select string_agg(coalesce(pr.name, nullif(pl.note, ''), 'Χωρίς έργο') || coalesce(' ' || pl.at_time, '')
                 || case when jsonb_array_length(pl.people) > 0 then ' (' || public.push_names(pl.people, g.uid) || ')' else '' end, ', '
                 order by pl.at_time nulls last, pl.created_at)
          into body from public.plans pl left join public.projects pr on pr.id = pl.project_id
         where pl.day = td and pl.deleted_at is null;
        body := 'Η ομάδα: ' || body;
      end if;
      for s in select * from public.push_to(null, 'morning') x where x.uid = g.uid loop
        res := res || jsonb_build_object('sid', s.sid, 'endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth, 'ttl', 14400,
          'title', 'Το σημερινό πρόγραμμα', 'body', left(body, 300), 'url', '#home', 'tag', 'am-' || td);
      end loop;
    end loop;
    return res;
  end if;

  if op <> 'event' then return res; end if;

  if t in ('in', 'out') then
    select * into r from public.presence where id = p ->> 'id';
    if not found or r.deleted_at is not null then return res; end if;
    if t = 'in' then
      actor := r.arrived_by; pref := 'checkin';
      if actor is null or r.arrived_at < now() - interval '6 hours' then return res; end if;
      select min(x.id) as lead_id, count(*)::int as n, min(x.arrived_at) as a0, null::timestamptz as l1, bool_and(x.user_id = actor) as solo, bool_or(x.user_id = actor) as inc,
             public.push_names(jsonb_agg(x.user_id order by public.push_nm(x.user_id)) filter (where x.user_id <> actor), null) as others
        into g from public.presence x
       where x.visit_id = r.visit_id and x.arrived_by = actor and x.deleted_at is null
         and abs(extract(epoch from x.arrived_at - r.arrived_at)) <= 120;
    else
      actor := r.left_by; pref := 'checkout';
      if actor is null or r.left_at is null or r.left_at < now() - interval '6 hours' then return res; end if;
      select min(x.id) as lead_id, count(*)::int as n, min(x.arrived_at) as a0, max(x.left_at) as l1, bool_and(x.user_id = actor) as solo, bool_or(x.user_id = actor) as inc,
             public.push_names(jsonb_agg(x.user_id order by public.push_nm(x.user_id)) filter (where x.user_id <> actor), null) as others
        into g from public.presence x
       where x.visit_id = r.visit_id and x.left_by = actor and x.deleted_at is null and x.left_at is not null
         and abs(extract(epoch from x.left_at - r.left_at)) <= 120;
    end if;
    lead := g.lead_id; n := g.n;
    insert into public.push_sent (key) values (t || ':' || lead) on conflict do nothing;
    if not found then return res; end if;
    select pr.id, pr.name into pid, pname from public.visits v join public.projects pr on pr.id = v.project_id where v.id = r.visit_id;
    url := '#e-' || coalesce(pid, '');  tag := t || '-' || r.visit_id;
    if t = 'in' then
      title := 'Check-in · ' || coalesce(pname, 'έργο');
      body := public.push_nm(actor) || ' · ' || public.push_hm(g.a0)
              || case when g.solo then '' when g.inc then ' · μαζί: ' || g.others else ' · για: ' || g.others end;
    else
      select left(x.text, 140) into extra from public.visit_posts x
       where x.visit_id = r.visit_id and x.created_by = actor and x.deleted_at is null and x.created_at > now() - interval '14 hours'
       order by x.created_at desc limit 1;
      title := 'Check-out · ' || coalesce(pname, 'έργο');
      body := public.push_nm(actor) || ' · ' || public.push_hm(g.a0) || '–' || public.push_hm(g.l1) || ' · '
              || case when g.solo then '' when g.inc then 'μαζί: ' || g.others || ' · ' else 'για: ' || g.others || ' · ' end
              || coalesce('«' || extra || '»', '');
      body := regexp_replace(body, ' · $', '');
    end if;

  elsif t = 'order' then
    select * into r from public.items where id = p ->> 'id';
    if not found or r.kind <> 'order' or r.deleted_at is not null or r.created_by is null or r.created_at < now() - interval '6 hours' then return res; end if;
    actor := r.created_by; pref := 'orders';
    select min(x.id) as lead_id, count(*)::int as n, count(distinct x.project_id) as np, min(x.project_id) as p1,
           string_agg(x.text || case when x.qty <> '' then ' ' || x.qty || coalesce(' ' || nullif(x.unit, ''), '') else '' end, ', ' order by x.created_at, x.id) as list
      into g from public.items x
     where x.kind = 'order' and x.created_by = actor and x.deleted_at is null
       and abs(extract(epoch from x.created_at - r.created_at)) <= 120;
    lead := g.lead_id; n := g.n;
    insert into public.push_sent (key) values ('order:' || lead) on conflict do nothing;
    if not found then return res; end if;
    if g.np = 1 and g.p1 is not null then select name into pname from public.projects where id = g.p1; end if;
    title := case when n = 1 then 'Νέα παραγγελία' else 'Νέες παραγγελίες · ' || n end;
    body := public.push_nm(actor) || ' · ' || left(g.list, 220) || case when length(g.list) > 220 then '…' else '' end || coalesce(' · ' || pname, '');
    url := '#erga'; tag := 'order-' || lead; ttl := 86400;

  elsif t = 'plan' then
    select * into r from public.plans where id = p ->> 'id';
    if not found then return res; end if;
    if p ? 'at' and (p ->> 'at')::timestamptz is distinct from r.updated_at then return res; end if;  -- έρχεται νεότερη αλλαγή
    actor := coalesce(r.updated_by, r.created_by); pref := 'plans';
    if actor is null or r.day < td or r.updated_at < now() - interval '1 hour' then return res; end if;
    insert into public.push_sent (key) values ('plan:' || r.id || ':' || floor(extract(epoch from r.updated_at) * 1000)::bigint) on conflict do nothing;
    if not found then return res; end if;
    select name into pname from public.projects where id = r.project_id;
    title := case when r.deleted_at is not null then 'Ακύρωση προγράμματος'
                  when coalesce((p ->> 'new')::boolean, false) or abs(extract(epoch from r.updated_at - r.created_at)) < 60 then 'Νέο πρόγραμμα'
                  else 'Αλλαγή προγράμματος' end;
    url := '#home'; tag := 'plan-' || r.id; ttl := 86400;
    for s in select * from public.push_to(actor, pref) loop
      body := public.push_nm(actor) || ' · ' || public.push_day(r.day) || coalesce(' ' || r.at_time, '') || ' · '
              || coalesce(pname, nullif(r.note, ''), 'Χωρίς έργο')
              || case when jsonb_array_length(r.people) > 0 then ' · ' || public.push_names(r.people, s.uid) else '' end
              || case when pname is not null and r.note <> '' then ' · ' || left(r.note, 80) else '' end;
      res := res || jsonb_build_object('sid', s.sid, 'endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth, 'ttl', ttl,
        'title', title, 'body', left(body, 300), 'url', url, 'tag', tag);
    end loop;
    return res;

  else
    return res;
  end if;

  for s in select * from public.push_to(actor, pref) loop
    res := res || jsonb_build_object('sid', s.sid, 'endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth, 'ttl', ttl,
      'title', title, 'body', left(body, 300), 'url', url, 'tag', tag);
  end loop;
  return res;
end $$;

-- 8. Η function εγγράφει συσκευές, παίρνει τα κλειδιά και γράφει τι παραδόθηκε.
create or replace function public.push_cfg() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('token', token, 'public_key', public_key, 'private_jwk', private_jwk, 'subject', subject)
    from public.push_keys where id = 1;
$$;
create or replace function public.push_cfg_set(pub text, jwk jsonb) returns jsonb
language sql security definer set search_path = public as $$
  update public.push_keys set public_key = pub, private_jwk = jwk where id = 1 and public_key is null;  -- κρατά τα πρώτα
  select public.push_cfg();
$$;
create or replace function public.push_sub_put(uid uuid, endpoint text, p256dh text, auth text, label text) returns int
language plpgsql security definer set search_path = public as $$
#variable_conflict use_column
begin
  if not exists (select 1 from public.profiles where id = uid and active) then
    raise exception 'Μόνο ενεργά μέλη της ομάδας δέχονται ειδοποιήσεις' using errcode = '42501';
  end if;
  insert into public.push_subs as x (user_id, endpoint, p256dh, auth, label)
  values (uid, push_sub_put.endpoint, push_sub_put.p256dh, push_sub_put.auth, left(coalesce(push_sub_put.label, ''), 60))
  on conflict (endpoint) do update set user_id = excluded.user_id, p256dh = excluded.p256dh, auth = excluded.auth,
    label = excluded.label, fails = 0, updated_at = now();
  insert into public.push_prefs (id) values (uid) on conflict (id) do nothing;
  return (select count(*) from public.push_subs s where s.user_id = uid);
end $$;
create or replace function public.push_sub_del(uid uuid, endpoint text) returns void
language sql security definer set search_path = public as $$
  delete from public.push_subs s where s.user_id = uid and s.endpoint = push_sub_del.endpoint;
$$;
create or replace function public.push_done(ok bigint[], gone bigint[], bad bigint[]) returns void
language sql security definer set search_path = public as $$
  update public.push_subs set fails = 0, last_ok_at = now() where id = any(ok);
  delete from public.push_subs where id = any(gone);
  update public.push_subs set fails = fails + 1 where id = any(bad);
  delete from public.push_subs where fails >= 15;
$$;

do $$ declare f text; begin
  foreach f in array array['push_nm(uuid)', 'push_names(jsonb,uuid)', 'push_to(uuid,text)', 'push_job(jsonb)', 'push_cfg()',
    'push_cfg_set(text,jsonb)', 'push_sub_put(uuid,text,text,text,text)', 'push_sub_del(uuid,text)', 'push_done(bigint[],bigint[],bigint[])'] loop
    execute format('revoke all on function public.%s from public, anon, authenticated', f);
    execute format('grant execute on function public.%s to service_role', f);
  end loop;
end $$;

-- 9. Η βάση ειδοποιεί τη function για κάθε γεγονός. Αν κάτι πάει στραβά, το check-in γράφεται κανονικά.
create or replace function public.push_fire(p jsonb) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare k record;
begin
  select token, fn_url, api_key into k from public.push_keys where id = 1;
  if k.token is null or to_regnamespace('net') is null then return; end if;
  execute 'select net.http_post(url := $1, body := $2, headers := $3, timeout_milliseconds := 10000)'
    using k.fn_url, p, jsonb_build_object('Content-Type', 'application/json', 'apikey', k.api_key, 'x-push-token', k.token);
exception when others then
  raise warning 'push_fire: %', sqlerrm;
end $$;
revoke all on function public.push_fire(jsonb) from public, anon, authenticated;

create or replace function public.push_on_presence() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' and new.arrived_by is not null and new.deleted_at is null then
    perform public.push_fire(jsonb_build_object('op', 'event', 't', 'in', 'id', new.id));
  end if;
  if new.left_at is not null and new.left_by is not null and new.deleted_at is null
     and (tg_op = 'INSERT' or old.left_at is null) then
    perform public.push_fire(jsonb_build_object('op', 'event', 't', 'out', 'id', new.id));
  end if;
  return null;
end $$;
drop trigger if exists push_presence on public.presence;
create trigger push_presence after insert or update on public.presence for each row execute function public.push_on_presence();

create or replace function public.push_on_item() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.kind = 'order' and new.deleted_at is null and new.created_by is not null then
    perform public.push_fire(jsonb_build_object('op', 'event', 't', 'order', 'id', new.id));
  end if;
  return null;
end $$;
drop trigger if exists push_items on public.items;
create trigger push_items after insert on public.items for each row execute function public.push_on_item();

create or replace function public.push_on_plan() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' or (new.day, new.project_id, new.people, new.at_time, new.note, new.deleted_at)
                     is distinct from (old.day, old.project_id, old.people, old.at_time, old.note, old.deleted_at) then
    perform public.push_fire(jsonb_build_object('op', 'event', 't', 'plan', 'id', new.id, 'at', new.updated_at, 'new', tg_op = 'INSERT'));
  end if;
  return null;
end $$;
drop trigger if exists push_plans on public.plans;
create trigger push_plans after insert or update on public.plans for each row execute function public.push_on_plan();

-- 10. Πρωινό πρόγραμμα: 05:00 και 06:00 UTC τις καθημερινές. Η function στέλνει μόνο σε όποιο από τα δύο
--     είναι 08:00 ώρα Ελλάδας, οπότε ακολουθεί μόνη της τη θερινή και τη χειμερινή ώρα.
do $$ begin
  if to_regnamespace('cron') is not null then
    perform cron.schedule('bt-push-morning', '0 5,6 * * 1-5', $c$select public.push_fire('{"op":"morning"}'::jsonb)$c$);
  end if;
exception when others then raise notice 'cron: %', sqlerrm;
end $$;

-- έλεγχος: 4 πίνακες και τα δύο εργαλεία, όλα με true
select tablename as check, rowsecurity as ok from pg_tables
 where schemaname = 'public' and tablename in ('push_keys', 'push_subs', 'push_prefs', 'push_sent')
union all select 'pg_net (η βάση ειδοποιεί τη function)', to_regnamespace('net') is not null
union all select 'pg_cron (πρωινό 08:00)', to_regnamespace('cron') is not null;
