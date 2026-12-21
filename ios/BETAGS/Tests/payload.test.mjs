import { test } from "node:test";
import assert from "node:assert/strict";
import {activityPayload,disposition} from "../Server/payload.mjs";
test("preserves actual null scores, does not invent zeroes or elapsed",()=>{
 const p=activityPayload({status:"NS"},false,100);
 assert.deepEqual(p.aps, {timestamp:100,event:"update","content-state":{status:"NS",homeGoals:null,awayGoals:null,minute:null},"stale-date":280});
});
test("live score and final event match Codable state",()=>{
 const s={status:"FT",homeGoals:2,awayGoals:1,minute:90};
 const p=activityPayload(s,true,100);
 assert.equal(p.aps.event,"end");assert.deepEqual(p.aps["content-state"],s);assert.equal(p.aps["dismissal-date"],1000);
});
test("retry transient errors; retire only invalid or ended tokens",()=>{
 assert.equal(disposition(200,"",false),"sent");
 assert.equal(disposition(200,"",true),"ended");
 assert.equal(disposition(410,"Unregistered",false),"invalid");
 assert.equal(disposition(429,"TooManyRequests",false),"retry");
 assert.equal(disposition(503,"",false),"retry");
 assert.equal(disposition(403,"ExpiredProviderToken",false),"retry");
});
test("invalid state rejected",()=>{assert.throws(()=>activityPayload({},false,100));});
