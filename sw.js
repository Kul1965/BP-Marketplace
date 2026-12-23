const CACHE='bp-marketplace-cloud-shell-76';
const CORE=[
  './',
  './index.html',
  './manifest.json',
  './manifest.json?v=4',
  './qrcode.min.js',
  './icons/bp2-icon-v4.svg',
  'https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2.121.0',
  'https://cdn.tailwindcss.com',
  'https://cdn.jsdelivr.net/npm/jsbarcode@3.11.6/dist/JsBarcode.all.min.js',
  'https://fonts.googleapis.com/css2?family=Inter:wght@400;600;700;800;900&family=Noto+Sans+Devanagari:wght@400;600;700;800&display=swap'
];
self.addEventListener('message',event=>{if(event.data?.type==='SKIP_WAITING')self.skipWaiting();});
self.addEventListener('install',event=>event.waitUntil((async()=>{
  const cache=await caches.open(CACHE);
  await Promise.all(CORE.map(async url=>{try{const response=await fetch(url,{cache:'reload'});if(response.ok)await cache.put(url,response.clone());}catch(error){console.warn('Precache skipped:',url,error);}}));
  await self.skipWaiting();
})()));
self.addEventListener('activate',event=>event.waitUntil((async()=>{
  for(const key of await caches.keys())if(key.startsWith('bp-marketplace-')&&key!==CACHE)await caches.delete(key);
  await self.clients.claim();
})()));
self.addEventListener('fetch',event=>{
  if(event.request.method!=='GET')return;
  event.respondWith((async()=>{
    const cache=await caches.open(CACHE);
    const cached=await cache.match(event.request);
    const refresh=(async()=>{
      const response=await fetch(event.request);
      if(response.ok)await cache.put(event.request,response.clone());
      return response;
    })().catch(()=>null);
    // Serve the installed app shell immediately; refresh it in the background.
    if(cached){event.waitUntil(refresh.then(()=>{}));return cached;}
    const response=await refresh;
    if(response)return response;
    if(event.request.mode==='navigate')return await cache.match('./index.html')||Response.error();
    return Response.error();
  })());
});
