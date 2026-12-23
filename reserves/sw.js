// Cache de l'application (pas des données). À chaque publication : changer le numéro ici et dans app.js (VERSION).
const V = 'reserves-v2.4';
const SHELL = ['./', './index.html', './style.css', './config.js', './back.js', './export.js', './app.js', './lib/supabase.js', './lib/jspdf.umd.min.js', './logo.png', './manifest.webmanifest', './icons/icon-192.png'];
self.addEventListener('install', e => { e.waitUntil(caches.open(V).then(c => c.addAll(SHELL))); self.skipWaiting(); });
// Ne supprime que ses propres anciens caches : l'outil de suivi partage la même adresse.
self.addEventListener('activate', e => { e.waitUntil(caches.keys().then(ks => Promise.all(ks.filter(k => k.startsWith('reserves-') && k !== V).map(k => caches.delete(k))))); self.clients.claim(); });
self.addEventListener('fetch', e => {
  const u = new URL(e.request.url);
  if (e.request.method !== 'GET' || u.origin !== location.origin) return;
  e.respondWith(fetch(e.request, {cache: 'no-cache'}).then(r => { if (r.ok) { const cp = r.clone(); caches.open(V).then(c => c.put(e.request, cp)); } return r; })
    .catch(() => caches.match(e.request)));
});
