-- Work Guide ΦΒ · Supabase · 02: «ping» για το ζωντανό μέσω API
-- Τρέχει μία φορά: Supabase → SQL Editor → New query → Run. Αν ξανατρέξει, δεν πειράζει τίποτα.
-- Επιστρέφει μόνο την ώρα του server. Δεν διαβάζει ούτε γράφει δεδομένα, γι' αυτό επιτρέπεται και χωρίς είσοδο.
-- Το χρησιμοποιεί η εργασία του GitHub, ώστε κάθε μέρα να υπάρχει κίνηση και από το API, όχι μόνο από τη βάση.
create or replace function public.ping()
returns timestamptz
language sql
stable
as $$ select now() $$;

revoke all on function public.ping() from public;
grant execute on function public.ping() to anon, authenticated;

select public.ping() as ok;
