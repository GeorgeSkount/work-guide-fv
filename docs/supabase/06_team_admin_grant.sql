-- =====================================================================
-- BT Energy · Supabase · 06: δικαίωμα της function «team-admin» στα μέλη
-- Τα νέα projects του Supabase (από 30 Μαΐου 2026) δεν δίνουν πια αυτόματα πρόσβαση στους πίνακες
-- ούτε στο service_role, που χρησιμοποιεί η function. Χωρίς αυτή τη γραμμή η function δεν βλέπει
-- ότι είσαι διαχειριστής και απαντά «Μόνο ο διαχειριστής διαχειρίζεται την ομάδα».
-- Τρέχει μία φορά: SQL Editor → New query → Run. Αν ξανατρέξει, δεν αλλάζει τίποτα.
-- =====================================================================
grant select, update on public.profiles to service_role;

-- έλεγχος: πρέπει να βγει true
select has_table_privilege('service_role', 'public.profiles', 'select') as team_admin_ok;
