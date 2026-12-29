/* Service worker — Asset checking
   หน้าแอป: network-first, ไฟล์ประกอบ: cache-first, คำขอไป Supabase: ไม่แตะเลย
   แก้ไฟล์ใน vendor/ icons/ data/ หรือ support.js แล้วต้องเปลี่ยนเลข CACHE */
const PREFIX = 'asset-checking-';
const CACHE = PREFIX + 'v2';
const SHELL = [
  './', './index.html', './manifest.json', './support.js',
  './vendor/react.production.min.js', './vendor/react-dom.production.min.js', './vendor/jsQR.js',
  './data/options.json',
  './icons/icon-192.png', './icons/icon-512.png', './icons/apple-touch-icon.png', './icons/favicon-32.png',
];

self.addEventListener('install', (e) => {
  e.waitUntil(
    caches.open(CACHE)
      .then((c) => Promise.allSettled(SHELL.map((u) => c.add(new Request(u, { cache: 'reload' })))))
      .then(() => self.skipWaiting())
  );
});

self.addEventListener('activate', (e) => {
  e.waitUntil(
    caches.keys()
      .then((keys) => Promise.all(keys.filter((k) => k.startsWith(PREFIX) && k !== CACHE).map((k) => caches.delete(k))))
      .then(() => self.clients.claim())
  );
});

self.addEventListener('message', (e) => {
  if (e.data === 'skipWaiting') self.skipWaiting();
});

self.addEventListener('fetch', (e) => {
  const req = e.request;
  if (req.method !== 'GET') return;
  const url = new URL(req.url);

  if (url.hostname.endsWith('supabase.co') || url.pathname.endsWith('/version.json')) return;

  // หน้าแอป: network-first เผื่อมีเวอร์ชันใหม่ ถ้าออฟไลน์ใช้ของในแคช
  const isDoc = req.mode === 'navigate' || (req.headers.get('accept') || '').includes('text/html');
  if (isDoc) {
    e.respondWith(
      fetch(req.url, { cache: 'no-cache', credentials: 'same-origin' })
        .then((res) => { const copy = res.clone(); if (res.ok) caches.open(CACHE).then((c) => c.put(req, copy)); return res; })
        .catch(() => caches.match(req).then((r) => r || caches.match('./index.html')))
    );
    return;
  }

  // ที่เหลือ (ไอคอน รูปครุภัณฑ์ ฟอนต์): cache-first แล้วเติมแคชเบื้องหลัง
  e.respondWith(
    caches.match(req).then((hit) => {
      if (hit) return hit;
      return fetch(req).then((res) => {
        if (res && res.ok && (url.origin === location.origin || url.hostname.includes('gstatic') || url.hostname.includes('googleapis'))) {
          const copy = res.clone(); caches.open(CACHE).then((c) => c.put(req, copy));
        }
        return res;
      }).catch(() => hit);
    })
  );
});
