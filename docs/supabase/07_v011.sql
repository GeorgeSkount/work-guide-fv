-- =====================================================================
-- BT Energy · Supabase · 07: στοιχεία έργου, εργάτες, υπενθύμιση check-out (v0.11)
-- Τρέχει μία φορά μετά το 06: SQL Editor → New query → Run. Αν ξανατρέξει, δεν χαλάει τίποτα.
-- Αν κάποτε ξανατρέξεις το 05_push.sql, τρέξε μετά ξανά και αυτό.
-- Δεν κρατάει κωδικούς ούτε προσωπικά στοιχεία: μόνο διευθύνσεις και ονόματα εργατών.
-- =====================================================================

-- 1. Έργο: αριθμός παροχής και δύο σύνδεσμοι (router, τηλεμετρία), με το port μέσα στη διεύθυνση
alter table public.projects add column if not exists supply_no  text;
alter table public.projects add column if not exists router_url text;
alter table public.projects add column if not exists tel_url    text;
do $$ begin
  begin alter table public.projects add constraint projects_supply_len check (char_length(supply_no) <= 40); exception when duplicate_object then null; end;
  begin alter table public.projects add constraint projects_router_len check (char_length(router_url) <= 300); exception when duplicate_object then null; end;
  begin alter table public.projects add constraint projects_tel_len check (char_length(tel_url) <= 600); exception when duplicate_object then null; end;
end $$;

-- 2. Εργάτες χωρίς λογαριασμό (μεροκάματο): μόνο όνομα
create table if not exists public.workers (
  id         text primary key check (char_length(id) between 1 and 40),
  first_name text not null check (char_length(btrim(first_name)) between 1 and 40),
  last_name  text not null default '' check (char_length(last_name) <= 40),
  active     boolean not null default true,
  created_at timestamptz not null default now(),
  created_by uuid references public.profiles(id) on delete set null,
  updated_at timestamptz not null default now(),
  updated_by uuid references public.profiles(id) on delete set null,
  deleted_at timestamptz,
  deleted_by uuid references public.profiles(id) on delete set null
);
create index if not exists workers_updated on public.workers(updated_at);
drop trigger if exists workers_stamp on public.workers;
create trigger workers_stamp before insert or update on public.workers for each row execute function public.stamp();
alter table public.workers enable row level security;
revoke all on public.workers from anon;
grant select, insert, update, delete on public.workers to authenticated;
grant select on public.workers to service_role;
drop policy if exists workers_select on public.workers;
create policy workers_select on public.workers for select to authenticated using (public.is_member());
drop policy if exists workers_insert on public.workers;
create policy workers_insert on public.workers for insert to authenticated with check (public.is_member());
drop policy if exists workers_update on public.workers;
create policy workers_update on public.workers for update to authenticated using (public.is_member()) with check (public.is_member());
drop policy if exists workers_delete on public.workers;
create policy workers_delete on public.workers for delete to authenticated using (public.is_admin());

-- 3. Παρουσία: ή μέλος ή εργάτης, ποτέ και τα δύο
alter table public.presence add column if not exists worker_id text references public.workers(id) on delete restrict;
alter table public.presence alter column user_id drop not null;
do $$ begin
  alter table public.presence add constraint presence_one_person check (num_nonnulls(user_id, worker_id) = 1);
exception when duplicate_object then null; end $$;
create index if not exists presence_worker on public.presence(worker_id);

-- ιστορικό αλλαγών: σε ποιον εργάτη αφορά μια διόρθωση ώρας
alter table public.visit_log add column if not exists who_worker text;
create or replace function public.visit_log_worker() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.tbl = 'presence' and new.who is null then
    new.who_worker := (select worker_id from public.presence where id = new.row_id);
  end if;
  return new;
end $$;
drop trigger if exists visit_log_worker on public.visit_log;
create trigger visit_log_worker before insert on public.visit_log for each row execute function public.visit_log_worker();

-- 4. Όλες οι αλλαγές με μία κλήση, τώρα και με τους εργάτες ('v' = έκδοση της βάσης)
create or replace function public.diary_changes(p_since timestamptz default null)
returns jsonb
language sql stable security invoker set search_path = public as $$
  select jsonb_build_object(
    'visits',   coalesce((select jsonb_agg(to_jsonb(v)) from public.visits v      where p_since is null or v.updated_at >= p_since), '[]'::jsonb),
    'presence', coalesce((select jsonb_agg(to_jsonb(s)) from public.presence s    where p_since is null or s.updated_at >= p_since), '[]'::jsonb),
    'posts',    coalesce((select jsonb_agg(to_jsonb(w)) from public.visit_posts w where p_since is null or w.updated_at >= p_since), '[]'::jsonb),
    'log',      coalesce((select jsonb_agg(to_jsonb(l)) from public.visit_log l   where p_since is null or l.changed_at >= p_since), '[]'::jsonb),
    'journal',  coalesce((select jsonb_agg(to_jsonb(j)) from public.journal j     where p_since is null or j.updated_at >= p_since), '[]'::jsonb),
    'plans',    coalesce((select jsonb_agg(to_jsonb(p)) from public.plans p       where p_since is null or p.updated_at >= p_since), '[]'::jsonb),
    'workers',  coalesce((select jsonb_agg(to_jsonb(k)) from public.workers k     where p_since is null or k.updated_at >= p_since), '[]'::jsonb),
    'v',        7,
    'now',      to_jsonb(now())
  );
$$;
revoke all on function public.diary_changes(timestamptz) from public, anon;
grant execute on function public.diary_changes(timestamptz) to authenticated;
do $$ begin
  begin alter publication supabase_realtime add table public.workers; exception when others then null; end;
end $$;

-- 5. Ειδοποιήσεις: ονόματα εργατών και «Ξεχάσατε check-out;» στις 16:00
do $$ begin
  if to_regclass('public.push_prefs') is not null then
    alter table public.push_prefs add column if not exists late boolean not null default true;
  end if;
end $$;

create or replace function public.push_pn(u uuid, w text) returns text
language sql stable security definer set search_path = public as $$
  select case when u is not null then public.push_nm(u)
    else coalesce((select nullif(btrim(k.first_name || case when k.last_name <> '' then ' ' || left(k.last_name, 1) || '.' else '' end), '')
                     from public.workers k where k.id = w), 'εργάτης') || ' (εργάτης)' end;
$$;
revoke all on function public.push_pn(uuid, text) from public, anon, authenticated;
grant execute on function public.push_pn(uuid, text) to service_role;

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

  -- «Ξεχάσατε check-out;» στις 16:00 ώρα Ελλάδας, σε όσους είναι ακόμη μέσα και σε όποιον έκανε το check-in
  if op = 'morning' and t = 'late' then
    if not coalesce((p ->> 'force')::boolean, false) and extract(hour from loc) <> 16 then return res; end if;
    for g in
      select v.id as vid, v.project_id as pid, min(x.arrived_at) as a0,
             string_agg(public.push_pn(x.user_id, x.worker_id), ', ' order by (x.worker_id is not null), public.push_pn(x.user_id, x.worker_id)) as names,
             array_remove(array_agg(distinct x.user_id) || array_agg(distinct x.arrived_by), null) as who
        from public.presence x join public.visits v on v.id = x.visit_id
       where x.left_at is null and x.deleted_at is null and v.day = td
       group by v.id, v.project_id
    loop
      insert into public.push_sent (key) values ('late:' || g.vid || ':' || td) on conflict do nothing;
      continue when not found;
      select name into pname from public.projects where id = g.pid;
      body := coalesce(pname, 'έργο') || ' · από ' || public.push_hm(g.a0) || ' · ' || g.names;
      for s in select * from public.push_to(null, 'late') x where x.uid = any(g.who) loop
        res := res || jsonb_build_object('sid', s.sid, 'endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth, 'ttl', 21600,
          'title', 'Ξεχάσατε check-out;', 'body', left(body, 300), 'url', '#out-' || g.vid, 'tag', 'late-' || g.vid);
      end loop;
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
      select min(x.id) as lead_id, count(*)::int as n, min(x.arrived_at) as a0, null::timestamptz as l1,
             bool_and(coalesce(x.user_id = actor, false)) as solo, bool_or(coalesce(x.user_id = actor, false)) as inc,
             string_agg(public.push_pn(x.user_id, x.worker_id), ', ' order by (x.worker_id is not null), public.push_pn(x.user_id, x.worker_id))
               filter (where x.user_id is distinct from actor) as others
        into g from public.presence x
       where x.visit_id = r.visit_id and x.arrived_by = actor and x.deleted_at is null
         and abs(extract(epoch from x.arrived_at - r.arrived_at)) <= 120;
    else
      actor := r.left_by; pref := 'checkout';
      if actor is null or r.left_at is null or r.left_at < now() - interval '6 hours' then return res; end if;
      select min(x.id) as lead_id, count(*)::int as n, min(x.arrived_at) as a0, max(x.left_at) as l1,
             bool_and(coalesce(x.user_id = actor, false)) as solo, bool_or(coalesce(x.user_id = actor, false)) as inc,
             string_agg(public.push_pn(x.user_id, x.worker_id), ', ' order by (x.worker_id is not null), public.push_pn(x.user_id, x.worker_id))
               filter (where x.user_id is distinct from actor) as others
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
    if p ? 'at' and (p ->> 'at')::timestamptz is distinct from r.updated_at then return res; end if;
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
revoke all on function public.push_job(jsonb) from public, anon, authenticated;
grant execute on function public.push_job(jsonb) to service_role;

-- ωράριο: 13:00 και 14:00 UTC κάθε μέρα· στέλνει μόνο σε όποιο από τα δύο είναι 16:00 ώρα Ελλάδας
do $$ begin
  if to_regnamespace('cron') is not null then
    perform cron.schedule('bt-push-late', '0 13,14 * * *', $c$select public.push_fire('{"op":"morning","t":"late"}'::jsonb)$c$);
  end if;
exception when others then raise notice 'cron: %', sqlerrm;
end $$;

-- έλεγχος: 4 γραμμές, όλες true
select 'έργα: παροχή, router, τηλεμετρία' as check, exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'projects' and column_name = 'tel_url') as ok
union all select 'εργάτες', (select rowsecurity from pg_tables where schemaname = 'public' and tablename = 'workers')
union all select 'παρουσίες με εργάτες', exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'presence' and column_name = 'worker_id')
union all select 'υπενθύμιση check-out 16:00', exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'push_prefs' and column_name = 'late');
