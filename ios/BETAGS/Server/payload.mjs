export function activityPayload(state, ending, timestamp=Math.floor(Date.now()/1000)) {
  if (!state || typeof state.status !== "string" || !Number.isInteger(timestamp)) throw Error("Invalid activity state");
  const content = {
    status:state.status,
    homeGoals:Number.isInteger(state.homeGoals) ? state.homeGoals : null,
    awayGoals:Number.isInteger(state.awayGoals) ? state.awayGoals : null,
    minute:Number.isInteger(state.minute) ? state.minute : null,
  };
  return {aps:{
    timestamp, event:ending ? "end" : "update", "content-state":content,
    ...(ending ? {"dismissal-date":timestamp+900} : {"stale-date":timestamp+180})
  }};
}
export function disposition(status,reason,ending) {
  if (status===200) return ending ? "ended" : "sent";
  if (status===410 || (status===400 && ["BadDeviceToken","DeviceTokenNotForTopic"].includes(reason))) return "invalid";
  return "retry";
}
