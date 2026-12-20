import webpush from "npm:web-push@3.6.7";
const origin = Deno.env.get("SUPABASE_URL")!;
const key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
Deno.serve(async req => {
  const passcode=req.headers.get("x-betags-worker");
  if(req.method!=="POST" || !passcode || !/^[a-f0-9]{64}$/.test(passcode)) return new Response("",{status:403});
  async function rpc(extra:Record<string,unknown>={}){
    const response=await fetch(origin+"/rest/v1/rpc/sc_live_paper_push_batch",{
      method:"POST",headers:{apikey:key,Authorization:"Bearer "+key,"Content-Type":"application/json"},
      body:JSON.stringify({passcode,...extra})
    });
    if(!response.ok) throw new Error(String(response.status));
    return await response.json();
  }
  let stage="claim";
  try{
    const data=await rpc();
    const opts={TTL:60,urgency:"high",vapidDetails:{subject:"https://arny2055.github.io/BetTraker/",publicKey:data.publicKey,privateKey:data.privateKey}};
    // Exercise signing and encryption locally without contacting a push service.
    if(!data.batch.length){
      stage="self-test";
      const auth=crypto.getRandomValues(new Uint8Array(16));
      const test=webpush.generateRequestDetails({endpoint:"https://web.push.apple.com/test",keys:{p256dh:webpush.generateVAPIDKeys().publicKey,auth:btoa(String.fromCharCode(...auth))}},'{"test":true}',opts);
      if(!test.body?.length || !test.headers.Authorization) throw Error();
    }
    stage="send";
    const results=[];
    for(const item of data.batch){
      let status=0;
      try{
        const remaining=Math.floor((Date.parse(item.expires_at)-Date.now())/1000);
        if(!Number.isFinite(remaining)||remaining<=2){results.push({id:item.id,status:499});if(results.length===5){await rpc({results});results.length=0}continue;}
        const sub=item.subscription, dest=new URL(sub.endpoint);
        if(dest.protocol!=="https:"||dest.port||dest.username||dest.password||!(/^(web\.push\.apple\.com|fcm\.googleapis\.com|updates\.push\.services\.mozilla\.com|([a-z0-9-]+\.)*notify\.windows\.com)$/.test(dest.hostname))) throw Error();
        const push=webpush.generateRequestDetails(sub,JSON.stringify({...item.payload,id:item.id}),{...opts,TTL:Math.min(60,remaining)});
        const response=await fetch(sub.endpoint,{method:"POST",headers:push.headers,body:new Uint8Array(push.body),redirect:"error",signal:AbortSignal.timeout(4000)});
        status=response.status;
        await response.body?.cancel();
      }catch{}
      results.push({id:item.id,status});
      if(results.length===5){await rpc({results});results.length=0}
    }
    if(results.length)await rpc({results});
    return Response.json({ok:true,processed:data.batch.length});
  }catch(e){return Response.json({ok:false,stage,code:/^\d{3}$/.test(e.message)?e.message:"error"},{status:500})}
});