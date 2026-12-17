// Work Guide ΦΒ · service worker: η εφαρμογή ανοίγει και χωρίς σήμα (εργοτάξιο, υπόγειο, χωράφι).
// Σελίδα και JSON: πρώτα το δίκτυο (για να έρχονται οι νέες εκδόσεις), αν δεν απαντήσει σε 4", το αντίγραφο.
// Εικόνες, γραμματοσειρές, εικονίδια: από το αντίγραφο. Τα δεδομένα της ομάδας (Supabase, GitHub) δεν περνούν από εδώ.
const C = 'wg-v1';
const CORE = ['./', './index.html', './manifest.webmanifest', './icon-192.png', './apple-touch-icon.png'];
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
