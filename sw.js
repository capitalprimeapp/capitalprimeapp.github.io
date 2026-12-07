const C='cp-app-2-6-1-07-12-2026-';
self.addEventListener('install',e=>{self.skipWaiting();e.waitUntil(caches.open(C).then(c=>c.addAll(['./','./index.html','./manifest.webmanifest','./icon-192.png','./icon-512.png'])).catch(()=>{}))});
self.addEventListener('activate',e=>{e.waitUntil(caches.keys().then(k=>Promise.all(k.filter(x=>x!==C).map(x=>caches.delete(x)))).then(()=>self.clients.claim()))});
/* só guarda os arquivos do próprio site; dados e comprovantes (Supabase) nunca passam pelo cache do navegador */
self.addEventListener('fetch',e=>{const r=e.request;if(r.method!=='GET')return;if(new URL(r.url).origin!==self.location.origin)return;
  if(new URL(r.url).pathname.indexOf('/img/')>=0){e.respondWith(caches.match(r).then(m=>m||fetch(r).then(x=>{const c=x.clone();caches.open(C).then(k=>k.put(r,c)).catch(()=>{});return x})));return}
  /* rede primeiro (sempre a versão mais nova); se a conexão estiver lenta (>4s) ou cair, abre a cópia guardada */
  const net=fetch(r).then(x=>{const c=x.clone();caches.open(C).then(k=>k.put(r,c)).catch(()=>{});return x});
  const old=()=>caches.match(r).then(m=>m||caches.match('./index.html'));
  e.respondWith(Promise.race([net,new Promise(ok=>setTimeout(()=>ok(null),4000))]).then(x=>x||old().then(m=>m||net)).catch(()=>old()))});
