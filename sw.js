const CACHE='bp-marketplace-cloud-shell-79';
const CORE=[
  './','./index.html','./manifest.json','./manifest.json?v=4',
  './qrcode.min.js','./icons/bp2-icon-v4.svg',
  'https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2.121.0',
  'https://cdn.tailwindcss.com',
  'https://cdn.jsdelivr.net/npm/jsbarcode@3.11.6/dist/JsBarcode.all.min.js',
  'https://fonts.googleapis.com/css2?family=Inter:wght@400;600;700;800;900&family=Noto+Sans+Devanagari:wght@400;600;700;800&display=swap'
];
self.addEventListener('message',event=>{if(event.data?.type==='SKIP_WAITING')self.skipWaiting();});
self.addEventListener('install',event=>event.waitUntil((async()=>{
  const cache=await caches.open(CACHE);
  await Promise.all(CORE.map(async url=>{try{const response=await fetch(url,{cache:'reload'});if(response.ok||response.type==='opaque')await cache.put(url,response.clone());}catch(error){console.warn('Precache skipped:',url,error);}}));
  await self.skipWaiting();
})()));
self.addEventListener('activate',event=>event.waitUntil((async()=>{
  for(const key of await caches.keys())if(key.startsWith('bp-marketplace-')&&key!==CACHE)await caches.delete(key);
  await self.clients.claim();
})()));
self.addEventListener('fetch',event=>{
  const request=event.request;
  if(request.method!=='GET')return;
  const url=new URL(request.url);
  const trustedStaticOrigin=url.origin===self.location.origin||[
    'https://cdn.jsdelivr.net','https://cdn.tailwindcss.com',
    'https://fonts.googleapis.com','https://fonts.gstatic.com'
  ].includes(url.origin);
  if(!trustedStaticOrigin||request.headers.has('authorization'))return;
  const path=url.pathname.toLowerCase();
  const isStaticAsset=request.mode==='navigate'||[
    '.html','.js','.css','.svg','.png','.webp','.jpg','.jpeg','.ico','.json','.woff','.woff2'
  ].some(ext=>path.endsWith(ext));
  if(!isStaticAsset)return;
  event.respondWith((async()=>{
    const cache=await caches.open(CACHE);
    const cached=await cache.match(request);
    if(cached){
      event.waitUntil(fetch(request).then(response=>{
        if(response.ok||response.type==='opaque')return cache.put(request,response.clone());
      }).catch(()=>{}));
      return cached;
    }
    try{
      const response=await fetch(request);
      if(response.ok||response.type==='opaque')await cache.put(request,response.clone());
      return response;
    }catch(error){
      if(request.mode==='navigate')return await cache.match('./index.html')||Response.error();
      return Response.error();
    }
  })());
});
