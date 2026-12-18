// External-monitor decision prototype. No scheduler, network client, secrets or deployment.
// Diagnostic input contains counters/times/SQLSTATE only; do not pass source content here.
export function alerts(d,now=Date.now()) {
 const result=[];
 if(!d)return ['diagnostics-unavailable'];
 if(d.drift)result.push('projection-drift');
 if(d.paused||d.workerPaused)result.push('owner-paused');
 if(d.pending>1000)result.push('backlog-high');
 if(d.pending>0&&d.lagSeconds>300)result.push('delivery-lag');
 if(d.pending>0&&d.leaseUntil&&Date.parse(d.leaseUntil)<now)result.push('lease-expired');
 if(d.crashes>=3)result.push('repeated-worker-crash');
 return result;
}
