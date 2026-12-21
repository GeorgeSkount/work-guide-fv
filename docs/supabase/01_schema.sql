-- =====================================================================
-- Work Guide ΦΒ · Supabase · 01: πίνακες, κανόνες ασφάλειας, αυτοματισμοί
-- Τρέχει μία φορά στο Supabase → SQL Editor → New query → Run.
-- Αν ξανατρέξει, δεν χαλάει τίποτα και δεν σβήνει δεδομένα.
-- =====================================================================

-- 1. Μέλη της ομάδας (ένα για κάθε λογαριασμό)
--    Όνομα και επώνυμο είναι υποχρεωτικά: αν λείπουν, το app τα ζητάει στην πρώτη σύνδεση.
--    must_change_pw: ο προσωρινός κωδικός αλλάζει υποχρεωτικά στην πρώτη σύνδεση.
create table if not exists public.profiles (
  id             uuid primary key references auth.users(id) on delete cascade,
  email          text not null default '' check (char_length(email) <= 254),
  first_name     text not null default '' check (char_length(first_name) <= 40),
  last_name      text not null default '' check (char_length(last_name) <= 40),
  name           text generated always as (btrim(first_name || ' ' || last_name)) stored,
  role           text not null default 'member' check (role in ('admin','member')),
  active         boolean not null default true,
  must_change_pw boolean not null default true,
  created_at     timestamptz not null default now()
);

-- 2. Έργα
create table if not exists public.projects (
  id         text primary key default replace(gen_random_uuid()::text, '-', ''),
  name       text not null check (char_length(name) between 1 and 120),
  place      text not null default '' check (char_length(place) <= 120),
  descr      text not null default '' check (char_length(descr) <= 240),
  next_visit date,
  status     text not null default 'active' check (status in ('active','done')),
  lat        double precision check (lat between -90 and 90),
  lng        double precision check (lng between -180 and 180),
  label      text not null default '' check (char_length(label) <= 60),
  created_at timestamptz not null default now(),
  created_by uuid references public.profiles(id) on delete set null,
  updated_at timestamptz not null default now(),
  updated_by uuid references public.profiles(id) on delete set null,
  deleted_at timestamptz,
  deleted_by uuid references public.profiles(id) on delete set null,
  constraint projects_latlng check ((lat is null) = (lng is null))
);

-- 3. Εκκρεμότητες, σημειώσεις, παραγγελίες (χωρίς έργο = «Γενικά»)
create table if not exists public.items (
  id         text primary key default replace(gen_random_uuid()::text, '-', ''),
  project_id text references public.projects(id) on delete set null,
  kind       text not null check (kind in ('todo','note','order')),
  text       text not null check (char_length(text) between 1 and 600),
  qty        text not null default '' check (char_length(qty) <= 12),
  unit       text not null default '' check (char_length(unit) <= 12),
  status     text not null default '' check (status in ('','open','done','need','ord','here')),
  due        date,
  assignee   uuid references public.profiles(id) on delete set null,
  closed_at  timestamptz,
  edited_at  timestamptz,
  created_at timestamptz not null default now(),
  created_by uuid references public.profiles(id) on delete set null,
  updated_at timestamptz not null default now(),
  updated_by uuid references public.profiles(id) on delete set null,
  deleted_at timestamptz,
  deleted_by uuid references public.profiles(id) on delete set null
);

create index if not exists projects_updated on public.projects(updated_at);
create index if not exists items_updated    on public.items(updated_at);
create index if not exists items_project    on public.items(project_id);
create index if not exists items_assignee   on public.items(assignee);

-- 4. Βοηθητικοί έλεγχοι: είναι ενεργό μέλος; είναι διαχειριστής;
create or replace function public.is_member() returns boolean
language sql stable security definer set search_path = public as $$
  select exists(select 1 from public.profiles where id = auth.uid() and active);
$$;

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists(select 1 from public.profiles where id = auth.uid() and active and role = 'admin');
$$;

-- 5. Κάθε νέος χρήστης παίρνει προφίλ· ο πρώτος γίνεται διαχειριστής
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
declare first_user boolean := not exists (select 1 from public.profiles);
begin
  insert into public.profiles (id, email, first_name, last_name, role, must_change_pw)
  values (new.id,
          lower(coalesce(new.email, '')),
          left(btrim(coalesce(new.raw_user_meta_data ->> 'first_name', '')), 40),
          left(btrim(coalesce(new.raw_user_meta_data ->> 'last_name', '')), 40),
          case when first_user then 'admin' else 'member' end,
          not first_user)
  on conflict (id) do nothing;
  return new;
end $$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- 6. Ποιος έγραψε / άλλαξε / έσβησε: το βάζει ο server, όχι η συσκευή
create or replace function public.stamp() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    new.created_by := coalesce(auth.uid(), new.created_by);
    new.created_at := coalesce(new.created_at, now());
    if new.deleted_at is not null then new.deleted_by := coalesce(auth.uid(), new.deleted_by); end if;
  else
    new.created_by := old.created_by;
    new.created_at := old.created_at;
    if new.deleted_at is distinct from old.deleted_at then
      new.deleted_by := case when new.deleted_at is null then null else coalesce(auth.uid(), new.deleted_by) end;
    else
      new.deleted_by := old.deleted_by;
    end if;
  end if;
  new.updated_by := coalesce(auth.uid(), new.updated_by);
  new.updated_at := now();
  return new;
end $$;

-- 7. Έργα σβήνει ή επαναφέρει μόνο ο διαχειριστής
create or replace function public.guard_project() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is not null and not public.is_admin() then
    if tg_op = 'INSERT' and new.deleted_at is not null then
      raise exception 'Μόνο ο διαχειριστής σβήνει έργα';
    elsif tg_op = 'UPDATE' and new.deleted_at is distinct from old.deleted_at then
      raise exception 'Μόνο ο διαχειριστής σβήνει ή επαναφέρει έργα';
    end if;
  end if;
  return new;
end $$;

-- 8. Ρόλο και ενεργοποίηση αλλάζει μόνο ο διαχειριστής
create or replace function public.guard_profile() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is not null and not public.is_admin()
     and (new.role is distinct from old.role or new.active is distinct from old.active
          or new.id is distinct from old.id or new.email is distinct from old.email
          or (new.must_change_pw and not old.must_change_pw)) then
    raise exception 'Μόνο ο διαχειριστής αλλάζει ρόλους, πρόσβαση και email';
  end if;
  return new;
end $$;

drop trigger if exists projects_guard on public.projects;
create trigger projects_guard before insert or update on public.projects
  for each row execute function public.guard_project();
drop trigger if exists projects_stamp on public.projects;
create trigger projects_stamp before insert or update on public.projects
  for each row execute function public.stamp();
drop trigger if exists items_stamp on public.items;
create trigger items_stamp before insert or update on public.items
  for each row execute function public.stamp();
drop trigger if exists profiles_guard on public.profiles;
create trigger profiles_guard before update on public.profiles
  for each row execute function public.guard_profile();

-- 9. Κανόνες ασφάλειας (Row Level Security): χωρίς σύνδεση δεν βλέπει κανείς τίποτα
alter table public.profiles enable row level security;
alter table public.projects enable row level security;
alter table public.items    enable row level security;

revoke all on public.profiles, public.projects, public.items from anon;
grant usage on schema public to authenticated;
grant select, update on public.profiles to authenticated;
grant select, update on public.profiles to service_role;   -- για τη function team-admin (νέα projects: χωρίς αυτόματα δικαιώματα)
grant select, insert, update, delete on public.projects, public.items to authenticated;

drop policy if exists "profiles_select" on public.profiles;
create policy "profiles_select" on public.profiles for select to authenticated
  using (public.is_member() or id = auth.uid());
drop policy if exists "profiles_update" on public.profiles;
create policy "profiles_update" on public.profiles for update to authenticated
  using (id = auth.uid() or public.is_admin())
  with check (id = auth.uid() or public.is_admin());

drop policy if exists "projects_select" on public.projects;
create policy "projects_select" on public.projects for select to authenticated using (public.is_member());
drop policy if exists "projects_insert" on public.projects;
create policy "projects_insert" on public.projects for insert to authenticated with check (public.is_member());
drop policy if exists "projects_update" on public.projects;
create policy "projects_update" on public.projects for update to authenticated using (public.is_member()) with check (public.is_member());
drop policy if exists "projects_delete" on public.projects;
create policy "projects_delete" on public.projects for delete to authenticated using (public.is_admin());

drop policy if exists "items_select" on public.items;
create policy "items_select" on public.items for select to authenticated using (public.is_member());
drop policy if exists "items_insert" on public.items;
create policy "items_insert" on public.items for insert to authenticated with check (public.is_member());
drop policy if exists "items_update" on public.items;
create policy "items_update" on public.items for update to authenticated using (public.is_member()) with check (public.is_member());
drop policy if exists "items_delete" on public.items;
create policy "items_delete" on public.items for delete to authenticated using (public.is_admin());

-- 10. «Ζωντανό»: το γράφει κάθε 3 μέρες η εργασία του GitHub, ώστε το δωρεάν project να μη σταματήσει ποτέ.
--     Το app το διαβάζει και προειδοποιεί αν η εργασία σταματήσει.
create table if not exists public.heartbeat (
  id   int primary key check (id = 1),
  at   timestamptz not null default now(),
  note text not null default ''
);
alter table public.heartbeat enable row level security;
revoke all on public.heartbeat from anon;
grant select on public.heartbeat to authenticated;
drop policy if exists "heartbeat_select" on public.heartbeat;
create policy "heartbeat_select" on public.heartbeat for select to authenticated using (public.is_member());
insert into public.heartbeat (id, note) values (1, 'δημιουργία') on conflict (id) do nothing;

-- 11. Ζωντανές ενημερώσεις: όταν γράφει ένας, το βλέπουν οι άλλοι αμέσως
do $$
begin
  begin alter publication supabase_realtime add table public.projects; exception when others then null; end;
  begin alter publication supabase_realtime add table public.items;    exception when others then null; end;
end $$;

-- Έλεγχος: πρέπει να δείξει 4 γραμμές με rowsecurity = true
select tablename, rowsecurity from pg_tables where schemaname = 'public' and tablename in ('profiles','projects','items','heartbeat');
