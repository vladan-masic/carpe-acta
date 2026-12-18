// Local contract prototype only. A future UI must provide durable owner-scoped storage.
// No app imports this module; tokens and credentials are never stored with the pending item.
import { digest } from '../realm-capture/recovery.mjs';
export function pendingFocus(owner,request,entry){
 if(entry.user_id!==owner)throw Error('Owner mismatch');
 const payload={p_request:request,p_kind:'focus',p_action:'confirm',p_payload:{entry:structuredClone(entry)}};
 return {owner,payload,fingerprint:digest(payload),source:'pending',reward:'not-submitted'};
}
export async function submitFocus(item,currentOwner,transport){
 if(item.owner!==currentOwner)throw Error('Reauthenticate the original account');
 if(digest(item.payload)!==item.fingerprint)throw Error('Pending payload changed');
 try{
  const ack=await transport(item.payload);
  // The transport captures its original session; the caller must only render results for that owner.
  if(ack.sourceSaved!==true||ack.request!==item.payload.p_request)throw Error('Invalid source receipt');
  return {...item,source:'saved',reward:ack.rewardStatus,throughSequence:ack.throughSequence};
 }catch(error){return {...item,source:'retry-required',reward:'unknown',errorCode:Number.isInteger(error.status)?error.status:0};}
}
