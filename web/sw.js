const prefix = 'kadry:' + self.registration.scope + ':';
const cache = prefix + '__VERSION__';
const files = __PRECACHE_FILES__;
const urls = new Set(files.map((path) => new URL(path, self.registration.scope).href));
self.addEventListener('install', (event) => {
  event.waitUntil(
    caches
      .open(cache)
      .then((store) => store.addAll(files.map((path) => new Request(path, { cache: 'reload' })))),
  );
});
self.addEventListener('activate', (event) => {
  event.waitUntil(
    Promise.all([
      caches
        .keys()
        .then((keys) =>
          Promise.all(keys.filter((k) => k.startsWith(prefix) && k !== cache).map((k) => caches.delete(k))),
        ),
      self.clients.claim(),
    ]),
  );
});
self.addEventListener('fetch', (event) => {
  const request = event.request;
  if (request.method !== 'GET') return;
  const url = new URL(request.url);
  if (request.mode === 'navigate' && url.pathname === new URL(self.registration.scope).pathname) {
    url.pathname += 'index.html';
    url.search = '';
  }
  if (urls.has(url.href))
    event.respondWith(
      caches.open(cache).then(async (store) => (await store.match(url.href)) || fetch(request)),
    );
});
