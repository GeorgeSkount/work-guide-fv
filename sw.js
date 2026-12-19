// BT Energy · service worker: η εφαρμογή ανοίγει και χωρίς σήμα (εργοτάξιο, υπόγειο, χωράφι),
// και δείχνει τις ειδοποιήσεις της ομάδας ακόμη κι όταν είναι κλειστή (v0.10).
// Σελίδα και JSON: πρώτα το δίκτυο (για να έρχονται οι νέες εκδόσεις), αν δεν απαντήσει σε 4", το αντίγραφο.
// Εικόνες, γραμματοσειρές, εικονίδια: από το αντίγραφο. Τα δεδομένα της ομάδας (Supabase, GitHub) δεν περνούν από εδώ.
const C = 'wg-v1';
const CORE = ['./', './index.html', './manifest.webmanifest', './icon-192.png', './apple-touch-icon.png', './badge-96.png'];
self.addEventListener('install', e => {
  e.waitUntil(caches.open(C).then(c => c.addAll(CORE)).catch(() => {}).then(() => self.skipWaiting()));
});
self.addEventListener('activate', e => {
  e.waitUntil(caches.keys().then(ks => Promise.all(ks.filter(k => k !== C).map(k => caches.delete(k)))).then(() => self.clients.claim()));
});
function save(req, res) {
  if (res && res.ok && res.type === 'basic') { const cp = res.clone(); caches.open(C).then(c => c.put(req, cp)).catch(() => {}); }
  return res;
}
self.addEventListener('fetch', e => {
  const r = e.request;
  if (r.method !== 'GET') return;
  const u = new URL(r.url);
  if (u.origin !== self.location.origin) return;
  const fresh = r.mode === 'navigate' || /\.(html|json)$/.test(u.pathname) || u.pathname.endsWith('/');
  if (fresh) {
    const net = fetch(r, { cache: 'no-store' }).then(res => save(r, res));
    const late = new Promise(ok => setTimeout(ok, 4000));
    e.respondWith(Promise.race([net.catch(() => null), late.then(() => null)]).then(res => res ||
      caches.match(r, { ignoreSearch: true }).then(m => m || (r.mode === 'navigate' ? caches.match('./index.html') : null)).then(m => m || net)));
    return;
  }
  e.respondWith(caches.match(r).then(m => m || fetch(r).then(res => /\.(jpe?g|png|svg|woff2?|webmanifest)$/.test(u.pathname) ? save(r, res) : res)));
});

// ---------- ειδοποιήσεις ομάδας ----------
// Το μήνυμα έρχεται κρυπτογραφημένο από τη function «push»: {t: τίτλος, b: κείμενο, u: πού ανοίγει, g: ομάδα}.
// Μήνυμα με ίδιο g αντικαθιστά το προηγούμενο (π.χ. δύο αλλαγές στο ίδιο πρόγραμμα).
function pushShow(d) {
  d = d || {};
  const o = { body: d.b || '', icon: './icon-192.png', badge: './badge-96.png', lang: 'el', data: { url: d.u || '#home' }, timestamp: Date.now() };
  if (d.g) { o.tag = d.g; o.renotify = true; }
  return self.registration.showNotification(d.t || 'BT Energy', o)
    .then(() => self.clients.matchAll({ type: 'window', includeUncontrolled: true }))
    .then(ws => { for (const w of ws) w.postMessage({ type: 'push' }); });
}
self.addEventListener('push', e => {
  let d = {};
  try { d = e.data ? e.data.json() : {}; } catch (_) { d = { b: e.data ? e.data.text() : '' }; }
  e.waitUntil(pushShow(d));
});
// Πάτημα στην ειδοποίηση: ανοίγει το app (ή φέρνει μπροστά το ανοιχτό) στο σωστό σημείο.
function pushOpen(url) {
  const to = new URL(url || '#home', self.registration.scope + 'index.html').href;
  return self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then(ws => {
    const w = ws.find(x => x.url.startsWith(self.registration.scope));
    if (w) return w.focus().catch(() => w).then(f => { (f || w).postMessage({ type: 'nav', url: to }); return 'focus'; });
    return self.clients.openWindow(to).then(() => 'open');
  });
}
self.addEventListener('notificationclick', e => {
  e.notification.close();
  e.waitUntil(pushOpen(e.notification.data && e.notification.data.url));
});
