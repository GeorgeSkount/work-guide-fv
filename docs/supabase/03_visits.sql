-- =====================================================================
-- Work Guide ΦΒ · Supabase · 03: επισκέψεις σε έργα (v0.8)
-- Τρέχει μία φορά μετά το 01 και το 02: SQL Editor → New query → Run.
-- Αν ξανατρέξει, δεν χαλάει τίποτα και δεν σβήνει δεδομένα.
-- =====================================================================

-- 1. Επίσκεψη: ένα έργο, μία μέρα. Το id είναι ίδιο σε όλα τα κινητά (v_<έργο>_<ΕΕΕΕΜΜΗΗ>),
--    οπότε δύο άτομα που πατούν Άφιξη στο ίδιο έργο την ίδια μέρα πέφτουν στην ίδια επίσκεψη.
create table if not exists public.visits (
  id         text primary key check (char_length(id) between 1 and 80),
  project_id text not null references public.projects(id) on delete cascade,
  day        date not null,
  created_at timestamptz not null default now(),
  created_by uuid references public.profiles(id) on delete set null,
  updated_at timestamptz not null default now(),
  updated_by uuid references public.profiles(id) on delete set null,
  deleted_at timestamptz,
  deleted_by uuid references public.profiles(id) on delete set null
);
create index if not exists visits_project on public.visits(project_id, day);
create index if not exists visits_updated on public.visits(updated_at);

-- 2. Παρουσία: ποιος ήταν στην επίσκεψη και πότε. Μία γραμμή για κάθε «ήρθε…έφυγε» κάθε ατόμου,
--    ώστε να γράφεται σωστά όταν η ομάδα χωρίζεται (δύο φεύγουν για άλλο έργο και γυρίζουν).
create table if not exists public.presence (
  id         text primary key check (char_length(id) between 1 and 40),
  visit_id   text not null references public.visits(id) on delete cascade,
  user_id    uuid not null references public.profiles(id) on delete cascade,
  arrived_at timestamptz not null,
  left_at    timestamptz,
  arrived_by uuid references public.profiles(id) on delete set null,
  left_by    uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  created_by uuid references public.profiles(id) on delete set null,
  updated_at timestamptz not null default now(),
  updated_by uuid references public.profiles(id) on delete set null,
  deleted_at timestamptz,
  deleted_by uuid references public.profiles(id) on delete set null,
  check (left_at is null or left_at >= arrived_at)
);
create index if not exists presence_visit on public.presence(visit_id);
create index if not exists presence_updated on public.presence(updated_at);

-- 3. «Τι κάναμε»: γράφει όποιος θέλει, κάθε γραμμή με όνομα και ώρα.
create table if not exists public.visit_posts (
  id         text primary key check (char_length(id) between 1 and 40),
  visit_id   text not null references public.visits(id) on delete cascade,
  kind       text not null default 'done' check (kind in ('done','note')),
  text       text not null check (char_length(text) between 1 and 2000),
  edited_at  timestamptz,
  created_at timestamptz not null default now(),
  created_by uuid references public.profiles(id) on delete set null,
  updated_at timestamptz not null default now(),
  updated_by uuid references public.profiles(id) on delete set null,
  deleted_at timestamptz,
  deleted_by uuid references public.profiles(id) on delete set null
);
create index if not exists posts_visit on public.visit_posts(visit_id);
create index if not exists posts_updated on public.visit_posts(updated_at);

-- 4. Ιστορικό αλλαγών: γράφεται μόνο από τη βάση, όταν κάποιος διορθώνει ώρες ή κείμενο.
create table if not exists public.visit_log (
  id         bigint generated always as identity primary key,
  visit_id   text not null references public.visits(id) on delete cascade,
  tbl        text not null,
  row_id     text not null,
  field      text not null,
  old_val    text,
  new_val    text,
  who        uuid,           -- σε ποιον αφορά (για ώρες: το άτομο)
  changed_by uuid references public.profiles(id) on delete set null,
  changed_at timestamptz not null default now()
);
create index if not exists log_visit on public.visit_log(visit_id);
create index if not exists log_changed on public.visit_log(changed_at);

-- 5. Προσωπικό «Τι έκανα σήμερα»: το βλέπει μόνο ο ίδιος (και ό,τι φαίνεται από το dashboard του Supabase).
create table if not exists public.journal (
  id         text primary key check (char_length(id) between 1 and 80),
  user_id    uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  day        date not null,
  text       text not null default '' check (char_length(text) <= 8000),
  picks      jsonb not null default '[]'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (user_id, day)
);
create index if not exists journal_updated on public.journal(updated_at);

-- 6. Οι εγγραφές («Για την επόμενη φορά») θυμούνται από ποια επίσκεψη γράφτηκαν.
alter table public.items add column if not exists visit_id text;

-- ---------- αυτοματισμοί ----------
drop trigger if exists visits_stamp on public.visits;
create trigger visits_stamp before insert or update on public.visits for each row execute function public.stamp();
drop trigger if exists presence_stamp on public.presence;
create trigger presence_stamp before insert or update on public.presence for each row execute function public.stamp();
drop trigger if exists posts_stamp on public.visit_posts;
create trigger posts_stamp before insert or update on public.visit_posts for each row execute function public.stamp();

-- ποιος πάτησε Άφιξη/Αναχώρηση το γράφει η βάση, όχι το κινητό
create or replace function public.presence_who() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    new.arrived_by := coalesce(auth.uid(), new.arrived_by);
    if new.left_at is not null then new.left_by := coalesce(auth.uid(), new.left_by); end if;
  else
    if new.arrived_at is not distinct from old.arrived_at then new.arrived_by := old.arrived_by; end if;
    if new.left_at is distinct from old.left_at then
      new.left_by := case when new.left_at is null then null else coalesce(auth.uid(), new.left_by) end;
    else
      new.left_by := old.left_by;
    end if;
  end if;
  return new;
end $$;
drop trigger if exists presence_who on public.presence;
create trigger presence_who before insert or update on public.presence for each row execute function public.presence_who();

create or replace function public.journal_stamp() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then new.user_id := coalesce(auth.uid(), new.user_id); new.created_at := coalesce(new.created_at, now());
  else new.user_id := old.user_id; new.created_at := old.created_at; end if;
  new.updated_at := now();
  return new;
end $$;
drop trigger if exists journal_stamp on public.journal;
create trigger journal_stamp before insert or update on public.journal for each row execute function public.journal_stamp();

-- ιστορικό: διόρθωση ώρας άφιξης, διόρθωση αναχώρησης που είχε ήδη γραφτεί, αφαίρεση ατόμου, αλλαγή κειμένου
create or replace function public.visit_log_write() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_table_name = 'presence' then
    if new.arrived_at is distinct from old.arrived_at then
      insert into public.visit_log(visit_id, tbl, row_id, field, old_val, new_val, who, changed_by)
      values (new.visit_id, 'presence', new.id, 'arrived_at', old.arrived_at::text, new.arrived_at::text, new.user_id, auth.uid());
    end if;
    if old.left_at is not null and new.left_at is distinct from old.left_at then
      insert into public.visit_log(visit_id, tbl, row_id, field, old_val, new_val, who, changed_by)
      values (new.visit_id, 'presence', new.id, 'left_at', old.left_at::text, new.left_at::text, new.user_id, auth.uid());
    end if;
    if new.deleted_at is distinct from old.deleted_at then
      insert into public.visit_log(visit_id, tbl, row_id, field, old_val, new_val, who, changed_by)
      values (new.visit_id, 'presence', new.id, 'deleted', old.deleted_at::text, new.deleted_at::text, new.user_id, auth.uid());
    end if;
  elsif tg_table_name = 'visit_posts' then
    if new.text is distinct from old.text then
      insert into public.visit_log(visit_id, tbl, row_id, field, old_val, new_val, who, changed_by)
      values (new.visit_id, 'visit_posts', new.id, 'text', old.text, new.text, old.created_by, auth.uid());
    end if;
    if new.deleted_at is distinct from old.deleted_at then
      insert into public.visit_log(visit_id, tbl, row_id, field, old_val, new_val, who, changed_by)
      values (new.visit_id, 'visit_posts', new.id, 'deleted', old.text, null, old.created_by, auth.uid());
    end if;
  end if;
  return new;
end $$;
drop trigger if exists presence_log on public.presence;
create trigger presence_log after update on public.presence for each row execute function public.visit_log_write();
drop trigger if exists posts_log on public.visit_posts;
create trigger posts_log after update on public.visit_posts for each row execute function public.visit_log_write();

-- ---------- κανόνες ασφαλείας ----------
alter table public.visits      enable row level security;
alter table public.presence    enable row level security;
alter table public.visit_posts enable row level security;
alter table public.visit_log   enable row level security;
alter table public.journal     enable row level security;

revoke all on public.visits, public.presence, public.visit_posts, public.visit_log, public.journal from anon;
grant select, insert, update, delete on public.visits, public.presence, public.visit_posts, public.journal to authenticated;
grant select on public.visit_log to authenticated;

do $$
declare t text;
begin
  foreach t in array array['visits','presence','visit_posts'] loop
    execute format('drop policy if exists %I on public.%I', t||'_select', t);
    execute format('create policy %I on public.%I for select to authenticated using (public.is_member())', t||'_select', t);
    execute format('drop policy if exists %I on public.%I', t||'_insert', t);
    execute format('create policy %I on public.%I for insert to authenticated with check (public.is_member())', t||'_insert', t);
    execute format('drop policy if exists %I on public.%I', t||'_update', t);
    execute format('create policy %I on public.%I for update to authenticated using (public.is_member()) with check (public.is_member())', t||'_update', t);
    execute format('drop policy if exists %I on public.%I', t||'_delete', t);
    execute format('create policy %I on public.%I for delete to authenticated using (public.is_admin())', t||'_delete', t);
  end loop;
end $$;

drop policy if exists "visit_log_select" on public.visit_log;
create policy "visit_log_select" on public.visit_log for select to authenticated using (public.is_member());

drop policy if exists "journal_own" on public.journal;
create policy "journal_own" on public.journal for all to authenticated
  using (user_id = auth.uid() and public.is_member()) with check (user_id = auth.uid() and public.is_member());

-- ---------- ό,τι άλλαξε από μια στιγμή και μετά, σε ένα αίτημα ----------
create or replace function public.diary_changes(p_since timestamptz default null)
returns jsonb
language sql stable security invoker set search_path = public as $$
  select jsonb_build_object(
    'visits',   coalesce((select jsonb_agg(to_jsonb(v)) from public.visits v      where p_since is null or v.updated_at >= p_since), '[]'::jsonb),
    'presence', coalesce((select jsonb_agg(to_jsonb(s)) from public.presence s    where p_since is null or s.updated_at >= p_since), '[]'::jsonb),
    'posts',    coalesce((select jsonb_agg(to_jsonb(w)) from public.visit_posts w where p_since is null or w.updated_at >= p_since), '[]'::jsonb),
    'log',      coalesce((select jsonb_agg(to_jsonb(l)) from public.visit_log l   where p_since is null or l.changed_at >= p_since), '[]'::jsonb),
    'journal',  coalesce((select jsonb_agg(to_jsonb(j)) from public.journal j     where p_since is null or j.updated_at >= p_since), '[]'::jsonb),
    'now',      to_jsonb(now())
  );
$$;
revoke all on function public.diary_changes(timestamptz) from public, anon;
grant execute on function public.diary_changes(timestamptz) to authenticated;

-- ζωντανές ενημερώσεις αργότερα (v0.9)
do $$ begin
  begin alter publication supabase_realtime add table public.visits; exception when others then null; end;
  begin alter publication supabase_realtime add table public.presence; exception when others then null; end;
  begin alter publication supabase_realtime add table public.visit_posts; exception when others then null; end;
end $$;

-- έλεγχος: 5 γραμμές με true
select tablename, rowsecurity from pg_tables
where schemaname = 'public' and tablename in ('visits','presence','visit_posts','visit_log','journal')
order by tablename;
