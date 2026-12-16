// Independent semantic model. It consumes canonical facts, never SQL mapping actions.
// Reuse the previously approved independent reversal/conservation oracle unchanged.
import { Oracle } from '../realm-authority/oracle.mjs';
export function periods(time,zone) {
  const parts=Object.fromEntries(new Intl.DateTimeFormat('en-CA',{timeZone:zone,year:'numeric',month:'2-digit',day:'2-digit'}).formatToParts(new Date(time)).map(p=>[p.type,p.value]));
  const day=`${parts.year}-${parts.month}-${parts.day}`, date=new Date(day+'T00:00:00Z');
  date.setUTCDate(date.getUTCDate()-((date.getUTCDay()+6)%7));
  return {day,week:date.toISOString().slice(0,10)};
}
class Accounting extends Oracle {
  constructor(){super();this.meta=new Map();this.periods=new Map();}
  period(kind,day){const key=kind+':'+day;if(!this.periods.has(key))this.periods.set(key,{kind,day,units:0,tasks:0,tips:0});return this.periods.get(key);}
  grant(key,nominal,day,week,bonus=false){
    if(this.claims.has(key))return;
    const d=this.period('day',day),w=this.period('week',week);
    const units=Math.min(nominal,40-w.units,bonus?nominal:12-d.units);
    if(!bonus)d.units+=units;w.units+=units;
    // Explicit independent extension: support is exempt from ordinary daily issuance,
    // but consumes the same weekly budget and settles debt at the same 50% rate.
    let left=Math.min(units,this.debt);
    this.wallet+=2*units-left;this.xp+=units;
    for(const debt of [...this.claims.values()].filter(c=>c.debt).sort((a,b)=>a.order-b.order)){
      const paid=Math.min(left,debt.debt);debt.debt-=paid;debt.recovered+=paid;left-=paid;
    }
    this.claims.set(key,{coins:2*units,xp:units,active:true,debt:0,recovered:0,order:0});
    this.meta.set(key,{day,week});this.check();
  }
}
export class ShadowOracle extends Accounting {
  constructor(variant='strict',zone='UTC'){super();this.variant=variant;this.zone=zone;this.sources=new Map();this.versions=new Map();this.cursor=0;}
  support(day,week){
    const focus=new Map();let valid=false;
    for(const f of this.sources.values())if(f.week===week&&f.eligible){
      if(f.kind==='task'&&f.active)valid=true;
      if(f.kind==='focus')focus.set(f.day,(focus.get(f.day)||0)+f.seconds);
    }
    valid ||= [...focus.values()].some(n=>n>=120);
    const key='support:'+week;
    if(valid)this.grant(key,6,day,week,true);
    this.toggle(key,valid);
  }
  focus(day,week){
    const seconds=[...this.sources.values()].filter(f=>f.kind==='focus'&&f.day===day&&f.eligible).reduce((n,f)=>n+f.seconds,0);
    for(const threshold of [120,600,1500]){
      const key=`focus:${day}:${threshold}`;
      if(seconds>=threshold)this.grant(key,2,day,week);
      this.toggle(key,seconds>=threshold);
    }
    this.support(day,week);
  }
  event(e,evidence=null){
    if(e.seq!==this.cursor+1)throw Error('Oracle sequence gap');
    const source=e.kind+':'+e.key, prior=this.versions.get(source), {day,week}=periods(e.accepted_at,this.zone);
    if(prior!==undefined&&e.source_version!==prior+1)throw Error('Oracle source version gap');
    const f=this.sources.get(source),fact=e.fact,original=fact.original;
    if(e.kind==='task'||e.kind==='tip'){
      if(!f&&fact.eligible){
        if(!fact.active||e.provenance!=='api_v1'||!['completed','created'].includes(e.transition))throw Error('Oracle origin missing');
        const d=this.period('day',day),w=this.period('week',week);
        if(e.kind==='task'){
          const n=[4,2,1][d.tasks++]||0;
          this.sources.set(source,{kind:'task',eligible:true,active:true,day,week});
          this.grant('task:'+e.key,n,day,week);this.support(day,week);
        }else{
          const key=`tip:${week}:${original.tip}`,eligible=d.tips<1&&w.tips<3&&!this.claims.has(key);
          this.sources.set(source,{kind:'tip',eligible,active:true,day,week,key});
          if(eligible){d.tips++;w.tips++;this.grant(key,1,day,week);}
        }
      }else if(f&&f.active!==fact.active){
        f.active=fact.active;
        if(f.eligible){this.toggle(e.kind==='task'?'task:'+e.key:f.key,f.active);if(e.kind==='task')this.support(f.day,f.week);}
      }
    }else if(e.kind==='focus'){
      if(!f&&prior===undefined){
        const candidate=this.variant==='strict'?fact.eligible:evidence?.live&&evidence?.owned_task&&e.provenance==='api_v1';
        if(candidate&&fact.active){
          const start=Date.parse(this.variant==='strict'?original.start:evidence.started_at),end=Date.parse(this.variant==='strict'?original.end:evidence.ended_at);
          const seconds=original.maximumSeconds,accepted=Date.parse(e.accepted_at);
          const eligible=Number.isFinite(start)&&Number.isFinite(end)&&start<end&&end<=accepted&&end>=accepted-7*86400000&&end-start>=seconds*1000&&end-start<=43200000&&
            ![...this.sources.values()].some(f=>f.kind==='focus'&&f.eligible&&start<f.end&&end>f.start);
          this.sources.set(source,{kind:'focus',eligible,active:true,day,week,start,end,maximum:seconds,seconds:eligible?seconds:0});
          this.focus(day,week);
        }
      }else if(f&&f.eligible){
        const seconds=fact.active?fact.current.seconds:0;
        if(seconds>f.maximum||seconds<0)throw Error('Oracle correction inflation');
        if(seconds!==f.seconds){f.seconds=seconds;f.active=seconds>0;this.focus(f.day,f.week);}
      }
    }else if(e.kind!=='subtask')throw Error('Oracle unsupported source');
    this.versions.set(source,e.source_version);this.cursor=e.seq;this.check();
  }
  comparable(){return {cursor:this.cursor,wallet:this.wallet,xp:this.xp,spent:this.spent,adjustment:this.debt,
    entitlements:[...this.claims].map(([key,c])=>({key,coins:c.coins,xp:c.xp,active:c.active,...this.meta.get(key)})).sort((a,b)=>a.key.localeCompare(b.key,'en')),
    periods:[...this.periods.values()].sort((a,b)=>(a.kind+a.day).localeCompare(b.kind+b.day,'en'))};}
}
