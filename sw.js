const C='cp-app-3-63-0-30-12-2026-';
const IC='cp-img-v1',LC='cp-lib-v1',IMGS=["img/337b567fe3.jpg", "img/4deffda16f.jpg", "img/6b3ddc4536.jpg", "img/aa4d513ca1.jpg", "img/c2a5c6bbba.jpg", "img/c401819bb5.jpg", "img/fc90afab81.jpg", "img/venda.mp3"],CARS=["img/v-0538afa50c.webp", "img/v-834a6f6b51.webp", "img/v-83aa555fda.bin", "img/v-a8689797bf.bin", "img/v-aa5481038a.webp", "img/v-b59fd61c17.bin", "img/v-c0e93a1e5c.webp", "img/v-c86d0b9d42.webp", "img/v-f719ba1384.webp"],TUDO=IMGS.concat(CARS);
self.addEventListener('install',e=>{self.skipWaiting();e.waitUntil(Promise.all([caches.open(C).then(c=>c.addAll(['./','./index.html','./manifest.webmanifest','./icon-192.png','./icon-512.png'])).catch(()=>{}),
  caches.open(IC).then(async c=>{for(const u of IMGS){try{if(!(await c.match(u))){const x=await fetch(u);if(x.ok)await c.put(u,x)}}catch(_){}}})]))});
self.addEventListener('activate',e=>{e.waitUntil(caches.keys().then(k=>Promise.all(k.filter(x=>x!==C&&x!==IC&&x!==LC).map(x=>caches.delete(x))))
  .then(()=>caches.open(IC)).then(c=>c.keys().then(ks=>Promise.all(ks.filter(r=>!TUDO.some(u=>r.url.endsWith('/'+u))).map(r=>c.delete(r))))).catch(()=>{}).then(()=>self.clients.claim()))});
self.addEventListener('message',e=>{if(e.data==='cp-off'){e.waitUntil(caches.open(IC).then(async c=>{let ok=0;for(const u of TUDO){try{if(!(await c.match(u))){const x=await fetch(u);if(x.ok){await c.put(u,x);ok++}}else ok++}catch(_){}
  try{e.source&&e.source.postMessage({tipo:'cp-off',ok,tot:TUDO.length})}catch(_){}}}))}});
/* notificações de venda (Web Push) */
self.addEventListener('push',e=>{let d={};try{d=e.data.json()}catch(_){try{d={titulo:'Capital Prime',corpo:e.data.text()}}catch(__){}}
  e.waitUntil(Promise.all([self.registration.showNotification(d.titulo||'Capital Prime',{body:d.corpo||'',icon:'./icon-192.png',badge:'./icon-192.png',tag:d.tag||undefined,vibrate:[200,100,200],data:{url:d.url||'./'}}),self.clients.matchAll({type:'window',includeUncontrolled:true}).then(l=>l.forEach(c=>c.postMessage({tipo:'venda'})))]))});
self.addEventListener('notificationclick',e=>{e.notification.close();const u=(e.notification.data&&e.notification.data.url)||'./';e.waitUntil(self.clients.matchAll({type:'window',includeUncontrolled:true}).then(l=>{for(const c of l){if('focus' in c){try{c.postMessage({cp:'abrir',url:u})}catch(_){}return c.focus()}}return self.clients.openWindow(u)}))});
/* só guarda os arquivos do próprio site; dados e comprovantes (Supabase) nunca passam pelo cache do navegador */
const CDN=/^https:\/\/(cdn\.jsdelivr\.net|unpkg\.com|cdnjs\.cloudflare\.com|fonts\.googleapis\.com|fonts\.gstatic\.com)\//;
self.addEventListener('fetch',e=>{const r=e.request;
  if(r.method==='POST'&&new URL(r.url).pathname.endsWith('/compartilhar')){e.respondWith((async()=>{try{const fd=await r.formData();const c=await caches.open('cp-share');for(const k of await c.keys())await c.delete(k);
      let i=0;for(const f of fd.getAll('f')){if(f&&f.size){await c.put('./__share/'+(i++),new Response(f,{headers:{'Content-Type':f.type||'application/octet-stream','X-Nome':encodeURIComponent(f.name||'comprovante.jpg')}}))}}
      const t=[fd.get('title'),fd.get('text')].filter(Boolean).join(' ').trim();if(t)await c.put('./__share/texto',new Response(t));}catch(_){}
    return Response.redirect('./index.html?compartilhar=1',303)})());return}
  if(r.method!=='GET')return;
  /* bibliotecas externas (Supabase, PDF, planilha): guardadas para o sistema abrir sem internet */
  if(CDN.test(r.url)){e.respondWith(caches.match(r).then(m=>m||fetch(r).then(x=>{if(x.ok){const c=x.clone();caches.open(LC).then(k=>k.put(r,c)).catch(()=>{})}return x})));return}
  if(new URL(r.url).origin!==self.location.origin)return;
  if(new URL(r.url).pathname.indexOf('/img/')>=0){e.respondWith(caches.match(r).then(m=>m||fetch(r).then(x=>{if(x.ok){const c=x.clone();caches.open(IC).then(k=>k.put(r,c)).catch(()=>{})}return x})));return}
  /* rede primeiro (sempre a versão mais nova); se a conexão estiver lenta (>4s) ou cair, abre a cópia guardada */
  const net=fetch(r).then(x=>{const c=x.clone();caches.open(C).then(k=>k.put(r,c)).catch(()=>{});return x});
  const old=()=>caches.match(r).then(m=>m||caches.match('./index.html'));
  e.respondWith(Promise.race([net,new Promise(ok=>setTimeout(()=>ok(null),4000))]).then(x=>x||old().then(m=>m||net)).catch(()=>old()))});
