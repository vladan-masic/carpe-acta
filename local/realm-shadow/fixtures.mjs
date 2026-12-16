import { createHash } from 'node:crypto';
export const uuid=label=>{const h=createHash('sha256').update('synthetic-shadow:'+label).digest('hex');return `${h.slice(0,8)}-${h.slice(8,12)}-${h.slice(12,16)}-${h.slice(16,20)}-${h.slice(20,32)}`;};
export class Stream {
  constructor(label){this.owner=uuid(label);this.events=[];this.evidence=new Map();this.sources=new Map();}
  emit(kind,key,fact,time,transition,provenance='api_v1'){
    const old=this.sources.get(kind+':'+key), source_version=(old?.source_version||0)+1;
    const e={owner:this.owner,seq:this.events.length+1,schema_version:1,kind,key,source_version,transition,provenance,accepted_at:new Date(time).toISOString(),fact:structuredClone(fact)};
    this.sources.set(kind+':'+key,e);this.events.push(e);return e;
  }
  task(label,time,done=true,{provenance='api_v1',archive=false}={}){
    const key=uuid(label),old=this.sources.get('task:'+key),first=!old,ever=old?.ever||old?.fact.current.done||false;
    const eligible=old?.fact.eligible||(!ever&&!old?.fact.deleted&&done&&provenance==='api_v1');
    const active=archive?old.fact.active:done;
    const fact={eligible,active,deleted:archive||old?.fact.deleted||false,original:old?.fact.original||{done},current:{done:archive?old.fact.current.done:done}};
    const transition=archive?'archived':eligible&&!old?.fact.active&&done?(ever?'restored':'completed'):eligible&&old?.fact.active&&!done?'corrected':first?'created':'changed';
    const e=this.emit('task',key,fact,time,transition,provenance);e.ever=ever||done;return key;
  }
  tip(label,tip,time,{active=true,provenance='api_v1'}={}){
    const key=label,old=this.sources.get('tip:'+key),eligible=old?.fact.eligible??provenance==='api_v1';
    this.emit('tip',key,{eligible,active,deleted:!active||old?.fact.deleted||false,original:old?.fact.original||{tip,done:true},current:{tip,done:active}},time,old?(active?'restored':'corrected'):'completed',provenance);return key;
  }
  focus(label,task,time,seconds,{server=true,start,end,provenance='api_v1',serverStart}={}){
    const key=uuid(label),t=Date.parse(time),endTime=end?Date.parse(end):t,startTime=start?Date.parse(start):endTime-seconds*1000;
    const ss=server?(serverStart?Date.parse(serverStart):t-seconds*1000):NaN;
    const owned=!!this.sources.get('task:'+task)&&!this.sources.get('task:'+task).fact.deleted;
    const eligible=provenance==='api_v1'&&owned&&Number.isFinite(ss)&&t-ss>=seconds*1000&&t-ss<=43200000&&
      ![...this.sources.values()].some(e=>e.kind==='focus'&&e.fact.eligible&&ss<Date.parse(e.fact.original.end)&&t>Date.parse(e.fact.original.start));
    const original={task,seconds,done:true,maximumSeconds:seconds,start:Number.isFinite(ss)?new Date(ss).toISOString():null,end:new Date(t).toISOString()};
    const e=this.emit('focus',key,{eligible,active:true,deleted:false,original,current:{task,seconds,done:true}},time,eligible?'completed':'created',provenance);
    this.evidence.set(e.seq,{owner:this.owner,key,seq:e.seq,started_at:new Date(startTime).toISOString(),ended_at:new Date(endTime).toISOString(),live:provenance==='api_v1',owned_task:owned});return key;
  }
  correctFocus(key,time,seconds,{archive=false,provenance='api_v1'}={}){
    const old=this.sources.get('focus:'+key),fact=structuredClone(old.fact);
    if(archive)fact.deleted=true;
    else{fact.active=seconds>0;fact.current.seconds=seconds;fact.current.done=seconds>0;fact.deleted ||= seconds===0;}
    this.emit('focus',key,fact,time,archive?'archived':seconds===0?'corrected':'restored',provenance);
  }
}
