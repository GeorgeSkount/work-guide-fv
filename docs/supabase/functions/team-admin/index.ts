// BT Energy · Edge Function «team-admin»
// Ο διαχειριστής φτιάχνει μέλη και δίνει νέους προσωρινούς κωδικούς από το app (Έργα → Ομάδα),
// χωρίς το secret key να βγει ποτέ από το Supabase.
// Στήσιμο: Supabase → Edge Functions → Deploy a new function → Via Editor → όνομα team-admin → επικόλληση → Deploy.
// Μετά: στις ρυθμίσεις της function, «Verify JWT with legacy secret» → OFF. Η function ελέγχει μόνη της ποιος την καλεί.
import { createClient } from 'npm:@supabase/supabase-js@2';

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, apikey, content-type, x-client-info',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { ...CORS, 'Content-Type': 'application/json' } });

function secretKey(): string {
  try {
    const k = JSON.parse(Deno.env.get('SUPABASE_SECRET_KEYS') || '{}');
    const v = k.default || Object.values(k)[0];
    if (typeof v === 'string' && v) return v;
  } catch (_) { /* παλιό project */ }
  return Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') || '';
}

// προσωρινός κωδικός 14 χαρακτήρων, χωρίς χαρακτήρες που μπερδεύονται (0/O, 1/l/I)
function tempPassword(): string {
  const A = 'abcdefghjkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  let s = '';
  for (const x of crypto.getRandomValues(new Uint8Array(12))) s += A[x % A.length];
  return `${s.slice(0, 4)}-${s.slice(4, 8)}-${s.slice(8, 12)}`;
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  if (req.method !== 'POST') return json(405, { error: 'Μόνο POST.' });

  const admin = createClient(Deno.env.get('SUPABASE_URL')!, secretKey(), { auth: { persistSession: false, autoRefreshToken: false } });

  // ποιος καλεί: πρέπει να είναι ενεργός διαχειριστής
  const token = (req.headers.get('Authorization') || '').replace(/^Bearer\s+/i, '');
  if (!token) return json(401, { error: 'Χρειάζεται σύνδεση.' });
  const { data: who, error: whoErr } = await admin.auth.getUser(token);
  if (whoErr || !who?.user) return json(401, { error: 'Η σύνδεση έληξε. Μπες ξανά.' });
  const { data: me, error: meErr } = await admin.from('profiles').select('role, active').eq('id', who.user.id).maybeSingle();
  if (meErr) return json(500, { error: `Η function δεν διαβάζει τα μέλη (${meErr.message}). Τρέξε το 06_team_admin_grant.sql.` });
  if (!me || !me.active || me.role !== 'admin') return json(403, { error: 'Μόνο ο διαχειριστής διαχειρίζεται την ομάδα.' });

  let body: Record<string, unknown> = {};
  try { body = await req.json(); } catch (_) { return json(400, { error: 'Λάθος αίτημα.' }); }

  if (body.action === 'create') {
    const email = String(body.email || '').trim().toLowerCase();
    const first = String(body.first_name || '').trim().slice(0, 40);
    const last = String(body.last_name || '').trim().slice(0, 40);
    if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) return json(400, { error: 'Το email δεν είναι σωστό.' });
    if (!first || !last) return json(400, { error: 'Χρειάζονται όνομα και επώνυμο.' });
    const pw = tempPassword();
    const { data, error } = await admin.auth.admin.createUser({
      email, password: pw, email_confirm: true, user_metadata: { first_name: first, last_name: last },
    });
    if (error) {
      const dup = /already|registered|exists/i.test(error.message);
      return json(dup ? 409 : 400, { error: dup ? 'Υπάρχει ήδη λογαριασμός με αυτό το email.' : error.message });
    }
    // το προφίλ το φτιάχνει ο trigger handle_new_user (μέλος, must_change_pw = true)
    return json(200, { id: data.user?.id, email, temp_password: pw });
  }

  if (body.action === 'reset') {
    const id = String(body.user_id || '');
    if (!id) return json(400, { error: 'Λείπει ο χρήστης.' });
    if (id === who.user.id) return json(400, { error: 'Τον δικό σου κωδικό τον αλλάζεις από το «Αλλαγή κωδικού».' });
    const pw = tempPassword();
    const { data, error } = await admin.auth.admin.updateUserById(id, { password: pw });
    if (error) return json(400, { error: error.message });
    const { error: pe } = await admin.from('profiles').update({ must_change_pw: true }).eq('id', id);
    if (pe) return json(500, { error: pe.message });
    return json(200, { email: data.user?.email, temp_password: pw });
  }

  return json(400, { error: 'Άγνωστη ενέργεια.' });
});
