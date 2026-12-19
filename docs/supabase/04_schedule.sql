-- =====================================================================
-- BT Energy · Supabase · 04: πρόγραμμα ομάδας (v0.9)
-- «Ποιοι πάνε πού και πότε». Γεμίζει το ημερολόγιο στον Πίνακα και
-- βάζει πρώτα τα προγραμματισμένα έργα στο Check-in.
-- Τρέχει μία φορά μετά το 03: SQL Editor → New query → Run.
-- Αν ξανατρέξει, δεν χαλάει τίποτα και δεν σβήνει δεδομένα.
-- =====================================================================

-- 1. Μία γραμμή = μία δουλειά στο πρόγραμμα: μέρα, έργο (ή κενό για γραφείο, αποθήκη),
--    ποιοι πάνε, ώρα αν υπάρχει, και τι θα γίνει.
create table if not exists public.plans (
  id         text primary key check (char_length(id) between 1 and 80),
  day        date not null,
  project_id text references public.projects(id) on delete cascade,
  people     jsonb not null default '[]'::jsonb check (jsonb_typeof(people) = 'array'),
  at_time    text check (at_time is null or at_time ~ '^[0-2][0-9]:[0-5][0-9]$'),
  note       text not null default '' check (char_length(note) <= 500),
  created_at timestamptz not null default now(),
  created_by uuid references public.profiles(id) on delete set null,
  updated_at timestamptz not null default now(),
  updated_by uuid references public.profiles(id) on delete set null,
  deleted_at timestamptz,
  deleted_by uuid references public.profiles(id) on delete set null
);
create index if not exists plans_day on public.plans(day);
create index if not exists plans_updated on public.plans(updated_at);

-- ποιος έγραψε ή άλλαξε το πρόγραμμα το γράφει η βάση
drop trigger if exists plans_stamp on public.plans;
create trigger plans_stamp before insert or update on public.plans for each row execute function public.stamp();

-- ---------- κανόνες ασφαλείας ----------
-- Στην αρχή το πρόγραμμα το γράφει όποιος είναι στην ομάδα. Σβήνει (μόνιμα) μόνο ο διαχειριστής·
-- τα υπόλοιπα μέλη το στέλνουν στον κάδο με deleted_at, όπως όλα.
alter table public.plans enable row level security;
revoke all on public.plans from anon;
grant select, insert, update, delete on public.plans to authenticated;

drop policy if exists plans_select on public.plans;
create policy plans_select on public.plans for select to authenticated using (public.is_member());
drop policy if exists plans_insert on public.plans;
create policy plans_insert on public.plans for insert to authenticated with check (public.is_member());
drop policy if exists plans_update on public.plans;
create policy plans_update on public.plans for update to authenticated using (public.is_member()) with check (public.is_member());
drop policy if exists plans_delete on public.plans;
create policy plans_delete on public.plans for delete to authenticated using (public.is_admin());

-- ---------- ό,τι άλλαξε, σε ένα αίτημα: τώρα και το πρόγραμμα ----------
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
    'now',      to_jsonb(now())
  );
$$;
revoke all on function public.diary_changes(timestamptz) from public, anon;
grant execute on function public.diary_changes(timestamptz) to authenticated;

do $$ begin
  begin alter publication supabase_realtime add table public.plans; exception when others then null; end;
end $$;

-- έλεγχος: 1 γραμμή, plans · true
select tablename, rowsecurity from pg_tables
where schemaname = 'public' and tablename = 'plans';
