'use strict';
// Cache only a public static offline message. Never cache application navigation,
// authentication, football data, user data, query strings or cross-origin requests.
const CACHE='betags-offline-v53',OFFLINE=new URL('offline.html',self.registration.scope).href;
self.addEventListener('install',e=>e.waitUntil(caches.open(CACHE).then(c=>c.add(new Request(OFFLINE,{cache:'reload',credentials:'omit'})))));
self.addEventListener('activate',e=>e.waitUntil(caches.keys().then(keys=>Promise.all(keys.filter(k=>k.startsWith('betags-offline-')&&k!==CACHE).map(k=>caches.delete(k))))));
self.addEventListener('fetch',e=>{const r=e.request,u=new URL(r.url),scope=new URL(self.registration.scope);if(r.method!=='GET'||r.mode!=='navigate'||u.origin!==scope.origin||!u.pathname.startsWith(scope.pathname)||u.search)return;e.respondWith(fetch(r).catch(async()=>await caches.match(OFFLINE,{cacheName:CACHE})||Response.error()));});
