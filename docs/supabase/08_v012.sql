-- BT Energy v0.12 · τρέχει μία φορά στο SQL Editor (ξανατρέχει χωρίς ζημιά). Θέλει πρώτα το 03_visits.sql.
-- 1. Το ιστορικό διορθώσεων το διαβάζουν μόνο οι διαχειριστές. Συνεχίζει να γράφεται για όλους.
drop policy if exists "visit_log_select" on public.visit_log;
create policy "visit_log_select" on public.visit_log for select to authenticated using (public.is_admin());

-- 2. Ζωντανές αλλαγές: όταν γράφει ένας, το βλέπουν οι άλλοι αμέσως (Supabase Realtime).
--    Οι κανόνες πρόσβασης ισχύουν και εδώ. Η «Η μέρα μου» και το ιστορικό δεν μπαίνουν.
do $$
declare t text;
begin
  if not exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    create publication supabase_realtime;
  end if;
  foreach t in array array['projects','items','visits','presence','visit_posts','plans','workers'] loop
    if to_regclass('public.' || t) is not null
       and not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t) then
      execute format('alter publication supabase_realtime add table public.%I', t);
    end if;
  end loop;
end $$;

-- Έλεγχος: 2 γραμμές, και οι δύο true
select 'ιστορικό μόνο για διαχειριστές' as "έλεγχος",
       exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'visit_log' and policyname = 'visit_log_select' and qual like '%is_admin%') as ok
union all
select 'ζωντανές αλλαγές',
       (select count(*) from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public'
         and tablename in ('projects','items','visits','presence','visit_posts','plans','workers'))
       = (select count(*) from pg_tables where schemaname = 'public'
         and tablename in ('projects','items','visits','presence','visit_posts','plans','workers'));
