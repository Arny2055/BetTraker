/* BETAGS V6 — network-first navigation; isolated static cache */
'use strict';
const BASE=new URL(self.registration.scope);
const PREFIX='betags-v6-static:'+BASE.pathname+':';
const CACHE=PREFIX+'1';
const STATIC=['offline.html','icons/icon-192.png','icons/icon-512.png','icons/icon-maskable-512.png','icons/apple-touch-icon.png','manifest.webmanifest'].map(p=>new URL(p,BASE).href);
const allowed=new Set(STATIC);
const offline=new URL('offline.html',BASE).href;
const index=new URL('index.html',BASE).href;
self.addEventListener('install',event=>{
  event.waitUntil(caches.open(CACHE).then(cache=>cache.addAll(STATIC.map(url=>new Request(url,{cache:'reload',credentials:'omit'})))));
});
self.addEventListener('activate',event=>{
  event.waitUntil((async()=>{for(const key of await caches.keys()){if(key.startsWith(PREFIX)&&key!==CACHE)await caches.delete(key);}await self.clients.claim();})());
});
self.addEventListener('fetch',event=>{
  const req=event.request;
  if(req.method!=='GET'||req.headers.has('Authorization'))return;
  const url=new URL(req.url);
  if(url.origin!==BASE.origin||url.search)return;
  if(req.mode==='navigate'&&(url.href===BASE.href||url.href===index)){
    // Prefer the current server version. Never put application/user responses in Cache Storage.
    event.respondWith(fetch(req,{cache:'no-cache'}).catch(async()=>{
      const cache=await caches.open(CACHE);
      return (await cache.match(offline))||new Response('BETAGS: sin conexión. Reconecta e inténtalo de nuevo.',{status:503,headers:{'Content-Type':'text/plain; charset=utf-8'}});
    }));return;
  }
  if(allowed.has(url.href))event.respondWith((async()=>{
    const cache=await caches.open(CACHE);
    return (await cache.match(url.href))||fetch(req);
  })());
});
