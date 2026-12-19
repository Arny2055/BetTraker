self.addEventListener('push',event=>{
 if(!event.data)return
 event.waitUntil((async()=>{
 const p=event.data.json()
 if(!Number.isInteger(p.fid)||!Number.isInteger(p.lid)||!/^\d{4}-\d\d-\d\d$/.test(p.day))return
 const dest=new URL('./',self.registration.scope)
 dest.search=new URLSearchParams({partido:p.fid,liga:p.lid,fecha:p.day})
 await self.registration.showNotification(p.title,{body:p.body,icon:new URL('betags-192.png',self.registration.scope).href,tag:'betags-'+p.id,data:{url:dest.href}})
 })())
})
self.addEventListener('notificationclick',event=>{
 event.notification.close()
 const dest=new URL(event.notification.data?.url||'./',self.registration.scope)
 if(dest.origin===self.location.origin&&dest.pathname===new URL(self.registration.scope).pathname)
 event.waitUntil(clients.openWindow(dest.href))
})