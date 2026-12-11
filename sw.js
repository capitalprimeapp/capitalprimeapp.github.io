const C='cp-app-3-22-0-11-12-2026-';
self.addEventListener('install',e=>{self.skipWaiting();e.waitUntil(caches.open(C).then(c=>c.addAll(['./','./index.html','./manifest.webmanifest','./icon-192.png','./icon-512.png'])).catch(()=>{}))});
self.addEventListener('activate',e=>{e.waitUntil(caches.keys().then(k=>Promise.all(k.filter(x=>x!==C).map(x=>caches.delete(x)))).then(()=>self.clients.claim()))});
/* notificações de venda (Web Push) */
self.addEventListener('push',e=>{let d={};try{d=e.data.json()}catch(_){try{d={titulo:'Capital Prime',corpo:e.data.text()}}catch(__){}}
  e.waitUntil(Promise.all([self.registration.showNotification(d.titulo||'Capital Prime',{body:d.corpo||'',icon:'./icon-192.png',badge:'./icon-192.png',tag:d.tag||undefined,vibrate:[200,100,200],data:{url:d.url||'./'}}),self.clients.matchAll({type:'window',includeUncontrolled:true}).then(l=>l.forEach(c=>c.postMessage({tipo:'venda'})))]))});
self.addEventListener('notificationclick',e=>{e.notification.close();const u=(e.notification.data&&e.notification.data.url)||'./';e.waitUntil(self.clients.matchAll({type:'window',includeUncontrolled:true}).then(l=>{for(const c of l){if('focus' in c)return c.focus()}return self.clients.openWindow(u)}))});
/* só guarda os arquivos do próprio site; dados e comprovantes (Supabase) nunca passam pelo cache do navegador */
const CDN=/^https:\/\/(cdn\.jsdelivr\.net|unpkg\.com|cdnjs\.cloudflare\.com)\//;
self.addEventListener('fetch',e=>{const r=e.request;if(r.method!=='GET')return;
  /* bibliotecas externas (Supabase, PDF, planilha): guardadas para o sistema abrir sem internet */
  if(CDN.test(r.url)){e.respondWith(caches.match(r).then(m=>m||fetch(r).then(x=>{if(x.ok){const c=x.clone();caches.open(C).then(k=>k.put(r,c)).catch(()=>{})}return x})));return}
  if(new URL(r.url).origin!==self.location.origin)return;
  if(new URL(r.url).pathname.indexOf('/img/')>=0){e.respondWith(caches.match(r).then(m=>m||fetch(r).then(x=>{const c=x.clone();caches.open(C).then(k=>k.put(r,c)).catch(()=>{});return x})));return}
  /* rede primeiro (sempre a versão mais nova); se a conexão estiver lenta (>4s) ou cair, abre a cópia guardada */
  const net=fetch(r).then(x=>{const c=x.clone();caches.open(C).then(k=>k.put(r,c)).catch(()=>{});return x});
  const old=()=>caches.match(r).then(m=>m||caches.match('./index.html'));
  e.respondWith(Promise.race([net,new Promise(ok=>setTimeout(()=>ok(null),4000))]).then(x=>x||old().then(m=>m||net)).catch(()=>old()))});
