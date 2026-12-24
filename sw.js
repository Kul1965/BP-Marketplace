const CACHE='bp-marketplace-cloud-shell-90';
const CORE=[
  './','./index.html','./manifest.json','./manifest.json?v=6',
  './qrcode.min.js','./icons/kp2-icon-v5.svg','./icons/apple-touch-icon.png',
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
    // Always check the network first for page navigations so iPhone/iPad
    // standalone apps do not stay pinned to an old cached HTML shell.
    if(request.mode==='navigate'){
      try{
        const fresh=await fetch(request,{cache:'no-store'});
        if(fresh.ok)await cache.put('./index.html',fresh.clone());
        return fresh;
      }catch(error){
        return await cache.match(request)||await cache.match('./index.html')||Response.error();
      }
    }
    const cached=await cache.match(request);
    const refreshableScript=/\.js(?:$|\?)/i.test(url.pathname)||url.hostname==='cdn.tailwindcss.com'||(url.hostname==='cdn.jsdelivr.net'&&url.pathname.includes('/@supabase/supabase-js'));
    if(refreshableScript){
      try{
        const response=await fetch(request,{cache:'no-store'});
        if(response.ok||response.type==='opaque')await cache.put(request,response.clone());
        return response;
      }catch(error){if(cached)return cached;return Response.error();}
    }
    if(cached)return cached;
    try{
      const response=await fetch(request);
      if(response.ok||response.type==='opaque')await cache.put(request,response.clone());
      return response;
    }catch(error){return Response.error();}
  })());
});
