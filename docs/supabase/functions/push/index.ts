// @ts-nocheck — ο κώδικας δοκιμάζεται εκτός Supabase (δοκιμές με ψεύτικη υπηρεσία push)· έτσι το deploy δεν σκαλώνει σε τύπους
// BT Energy · Edge Function «push» (v0.10)
// Στέλνει τις ειδοποιήσεις της ομάδας στα κινητά και στους υπολογιστές, ακόμη κι όταν το app είναι κλειστό.
// Τη φωνάζει η βάση (05_push.sql) σε κάθε check-in, check-out, παραγγελία, αλλαγή προγράμματος και στις 08:00,
// και το app για να εγγράψει ή να βγάλει μια συσκευή.
// Στήσιμο: Supabase → Edge Functions → Deploy a new function → Via Editor → όνομα push → επικόλληση → Deploy.
// Μετά: στις ρυθμίσεις της function, «Verify JWT with legacy secret» → OFF. Η function ελέγχει μόνη της ποιος την καλεί.
// Κανένα κλειδί δεν μπαίνει με το χέρι: τα κλειδιά των ειδοποιήσεων (VAPID) φτιάχνονται εδώ την πρώτη φορά
// και φυλάγονται στη βάση. Κρυπτογράφηση RFC 8291 (aes128gcm) και υπογραφή RFC 8292, μόνο με WebCrypto.

type Cfg = { token: string; public_key: string | null; private_jwk: JsonWebKey | null; subject: string };
type Job = { sid: number; endpoint: string; p256dh: string; auth: string; title: string; body: string; url: string; tag: string; ttl?: number };

const env = (k: string) => Deno.env.get(k) || '';
const SB = () => env('SUPABASE_URL').replace(/\/$/, '');
function secretKey(): string {
  try {
    const k = JSON.parse(env('SUPABASE_SECRET_KEYS') || '{}');
    const v = k.default || Object.values(k)[0];
    if (typeof v === 'string' && v) return v;
  } catch (_) { /* παλιό project */ }
  return env('SUPABASE_SERVICE_ROLE_KEY');
}

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, apikey, content-type, x-client-info',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { ...CORS, 'Content-Type': 'application/json' } });

// ---------- βάση ----------
async function rpc(name: string, args: Record<string, unknown>): Promise<any> {
  const k = secretKey();
  const r = await fetch(`${SB()}/rest/v1/rpc/${name}`, {
    method: 'POST',
    headers: { apikey: k, Authorization: `Bearer ${k}`, 'Content-Type': 'application/json' },
    body: JSON.stringify(args),
  });
  const t = await r.text();
  if (!r.ok) {
    let m = t; try { m = JSON.parse(t).message || t; } catch (_) { /* κείμενο */ }
    throw Object.assign(new Error(m), { status: r.status });
  }
  return t ? JSON.parse(t) : null;
}
async function who(token: string): Promise<string | null> {
  if (!token) return null;
  const r = await fetch(`${SB()}/auth/v1/user`, { headers: { apikey: secretKey(), Authorization: `Bearer ${token}` } });
  if (!r.ok) return null;
  const u = await r.json();
  return typeof u?.id === 'string' ? u.id : null;
}

// ---------- βοηθητικά ----------
const te = new TextEncoder();
function b64u(b: Uint8Array): string {
  let s = '';
  for (const x of b) s += String.fromCharCode(x);
  return btoa(s).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}
function unb64u(s: string): Uint8Array {
  s = s.replace(/-/g, '+').replace(/_/g, '/');
  while (s.length % 4) s += '=';
  return Uint8Array.from(atob(s), (c) => c.charCodeAt(0));
}
function cat(...a: Uint8Array[]): Uint8Array {
  const o = new Uint8Array(a.reduce((n, x) => n + x.length, 0));
  let i = 0;
  for (const x of a) { o.set(x, i); i += x.length; }
  return o;
}
const raw = async (k: CryptoKey) => new Uint8Array(await crypto.subtle.exportKey('raw', k));

// ---------- κλειδιά VAPID: τα πρώτα που θα γραφτούν μένουν για πάντα ----------
let CFG: Cfg | null = null, CFG_AT = 0;
async function cfg(create: boolean, fresh = false): Promise<Cfg> {
  if (!fresh && CFG && CFG.public_key && Date.now() - CFG_AT < 600000) return CFG;
  let c: Cfg = await rpc('push_cfg', {});
  if (!c.public_key && create) {
    const kp = await crypto.subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, true, ['sign', 'verify']) as CryptoKeyPair;
    const jwk = await crypto.subtle.exportKey('jwk', kp.privateKey);
    c = await rpc('push_cfg_set', { pub: b64u(await raw(kp.publicKey)), jwk });
  }
  CFG = c; CFG_AT = Date.now();
  return c;
}
async function signer(c: Cfg): Promise<(endpoint: string) => Promise<string>> {
  const key = await crypto.subtle.importKey('jwk', { ...c.private_jwk!, key_ops: ['sign'] }, { name: 'ECDSA', namedCurve: 'P-256' }, false, ['sign']);
  const cache = new Map<string, string>();
  return async (endpoint: string) => {
    const aud = new URL(endpoint).origin;
    if (!cache.has(aud)) {
      const h = b64u(te.encode(JSON.stringify({ typ: 'JWT', alg: 'ES256' })));
      const p = b64u(te.encode(JSON.stringify({ aud, exp: Math.floor(Date.now() / 1000) + 12 * 3600, sub: c.subject })));
      const sig = new Uint8Array(await crypto.subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, key, te.encode(`${h}.${p}`)));
      cache.set(aud, `vapid t=${h}.${p}.${b64u(sig)}, k=${c.public_key}`);
    }
    return cache.get(aud)!;
  };
}

// ---------- κρυπτογράφηση μηνύματος για τη συγκεκριμένη συσκευή (RFC 8291) ----------
async function hkdf(salt: Uint8Array, ikm: Uint8Array, info: Uint8Array, bytes: number): Promise<Uint8Array> {
  const k = await crypto.subtle.importKey('raw', ikm, 'HKDF', false, ['deriveBits']);
  return new Uint8Array(await crypto.subtle.deriveBits({ name: 'HKDF', hash: 'SHA-256', salt, info }, k, bytes * 8));
}
export async function encrypt(p256dh: string, authSecret: string, data: Uint8Array): Promise<Uint8Array> {
  const ua = unb64u(p256dh), auth = unb64u(authSecret);
  const uaKey = await crypto.subtle.importKey('raw', ua, { name: 'ECDH', namedCurve: 'P-256' }, false, []);
  const eph = await crypto.subtle.generateKey({ name: 'ECDH', namedCurve: 'P-256' }, true, ['deriveBits']) as CryptoKeyPair;
  const asPub = await raw(eph.publicKey);
  const shared = new Uint8Array(await crypto.subtle.deriveBits({ name: 'ECDH', public: uaKey }, eph.privateKey, 256));
  const ikm = await hkdf(auth, shared, cat(te.encode('WebPush: info\0'), ua, asPub), 32);
  const salt = crypto.getRandomValues(new Uint8Array(16));
  const cek = await hkdf(salt, ikm, te.encode('Content-Encoding: aes128gcm\0'), 16);
  const nonce = await hkdf(salt, ikm, te.encode('Content-Encoding: nonce\0'), 12);
  const k = await crypto.subtle.importKey('raw', cek, 'AES-GCM', false, ['encrypt']);
  const ct = new Uint8Array(await crypto.subtle.encrypt({ name: 'AES-GCM', iv: nonce }, k, cat(data, new Uint8Array([2]))));
  const head = new Uint8Array(21);
  head.set(salt);
  new DataView(head.buffer).setUint32(16, 4096);
  head[20] = 65;
  return cat(head, asPub, ct);
}

// ---------- αποστολή ----------
// Μόνο στις υπηρεσίες push των browsers (Google, Apple, Mozilla, Microsoft).
const HOSTS = /(^|\.)(fcm\.googleapis\.com|android\.googleapis\.com|push\.apple\.com|push\.services\.mozilla\.com|notify\.windows\.com)$/;
function hostOk(endpoint: string): boolean {
  try {
    const u = new URL(endpoint);
    if (u.protocol !== 'https:') return false;
    const extra = env('PUSH_TEST_HOSTS'); // μόνο για τις τοπικές δοκιμές
    return HOSTS.test(u.hostname) || (!!extra && extra.split(',').includes(u.host));
  } catch (_) { return false; }
}

async function sendAll(jobs: Job[], c: Cfg): Promise<{ ok: number; gone: number; bad: number }> {
  if (!jobs.length) return { ok: 0, gone: 0, bad: 0 };
  const sign = await signer(c);
  const ok: number[] = [], gone: number[] = [], bad: number[] = [];
  await Promise.all(jobs.map(async (j) => {
    try {
      if (!hostOk(j.endpoint)) { gone.push(j.sid); return; }
      const payload = te.encode(JSON.stringify({ t: j.title, b: j.body, u: j.url, g: j.tag }));
      const r = await fetch(j.endpoint, {
        method: 'POST',
        headers: {
          Authorization: await sign(j.endpoint),
          TTL: String(j.ttl || 21600),
          Urgency: 'high',
          'Content-Encoding': 'aes128gcm',
          'Content-Type': 'application/octet-stream',
        },
        body: await encrypt(j.p256dh, j.auth, payload),
      });
      await r.body?.cancel();
      if (r.status >= 200 && r.status < 300) ok.push(j.sid);
      else if (r.status === 404 || r.status === 410) gone.push(j.sid);
      else { bad.push(j.sid); console.log('push', r.status, new URL(j.endpoint).host); }
    } catch (e) {
      bad.push(j.sid); console.log('push error', String(e));
    }
  }));
  await rpc('push_done', { ok, gone, bad }).catch((e) => console.log('push_done', String(e)));
  return { ok: ok.length, gone: gone.length, bad: bad.length };
}

async function runJob(body: Record<string, unknown>): Promise<unknown> {
  // λίγη αναμονή: όταν η ομάδα κάνει check-in μαζί ή γράφει «τι κάναμε» μαζί με το check-out,
  // να φτάσουν όλα στη βάση και να φύγει μία ειδοποίηση με όλα
  if (body.op === 'event') await new Promise((r) => setTimeout(r, +(env('PUSH_WAIT_MS') || 2500)));
  const c = await cfg(false);
  if (!c.public_key) return { ok: 0, gone: 0, bad: 0 }; // καμία συσκευή δεν έχει εγγραφεί ακόμη
  const p: Record<string, unknown> = { op: body.op, t: body.t, id: body.id };
  if (body.at) p.at = body.at;
  if (body.new) p.new = body.new;
  const jobs: Job[] = await rpc('push_job', { p });
  return await sendAll(jobs || [], c);
}

export async function handle(req: Request): Promise<Response> {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  if (req.method !== 'POST') return json(405, { error: 'Μόνο POST.' });
  let body: Record<string, unknown> = {};
  try { body = await req.json(); } catch (_) { return json(400, { error: 'Λάθος αίτημα.' }); }
  const op = String(body.op || '');

  try {
    // από τη βάση (triggers και πρωινό): με το token που ξέρουν μόνο η βάση και η function
    if (op === 'event' || op === 'morning') {
      const tok = req.headers.get('x-push-token') || '';
      let c = await cfg(false);
      if (tok !== c.token) c = await cfg(false, true);
      if (!c.token || tok.length !== c.token.length || tok !== c.token) return json(401, { error: 'Λάθος token.' });
      const job = runJob(body).catch((e) => console.log('job', String(e)));
      const rt = (globalThis as any).EdgeRuntime;
      if (rt && typeof rt.waitUntil === 'function') { rt.waitUntil(job); return json(202, { ok: true }); }
      return json(200, { ok: true, result: await job });
    }

    // από το app: μόνο συνδεδεμένα μέλη
    const uid = await who((req.headers.get('Authorization') || '').replace(/^Bearer\s+/i, ''));
    if (!uid) return json(401, { error: 'Η σύνδεση έληξε. Μπες ξανά.' });

    if (op === 'key') {
      const c = await cfg(true, true);
      return json(200, { key: c.public_key });
    }
    const endpoint = String(body.endpoint || '');
    if (op === 'sub') {
      const p256dh = String(body.p256dh || ''), auth = String(body.auth || '');
      if (!hostOk(endpoint)) return json(400, { error: 'Αυτός ο browser δεν υποστηρίζεται για ειδοποιήσεις.' });
      if (!/^[A-Za-z0-9_-]{80,100}$/.test(p256dh) || !/^[A-Za-z0-9_-]{16,30}$/.test(auth)) return json(400, { error: 'Λάθος στοιχεία συσκευής.' });
      const n = await rpc('push_sub_put', { uid, endpoint, p256dh, auth, label: String(body.label || '').slice(0, 60) });
      return json(200, { ok: true, devices: n });
    }
    if (op === 'unsub') {
      await rpc('push_sub_del', { uid, endpoint });
      return json(200, { ok: true });
    }
    if (op === 'test') {
      const c = await cfg(true);
      const jobs: Job[] = await rpc('push_job', { p: { op: 'test', uid, endpoint: endpoint || null } });
      if (!jobs.length) return json(404, { error: 'Αυτή η συσκευή δεν είναι γραμμένη για ειδοποιήσεις. Πάτα «Ενεργοποίηση».' });
      const r = await sendAll(jobs, c);
      return json(r.ok ? 200 : 502, { ...r, error: r.ok ? undefined : 'Η υπηρεσία ειδοποιήσεων δεν δέχτηκε το μήνυμα.' });
    }
    return json(400, { error: 'Άγνωστη ενέργεια.' });
  } catch (e) {
    const s = (e as any)?.status;
    return json(s === 403 || s === 401 ? 403 : 500, { error: String((e as any)?.message || e) });
  }
}

if (!(globalThis as any).__PUSH_TEST__) Deno.serve(handle);
