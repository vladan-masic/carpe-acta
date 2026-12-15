import { createHash } from 'node:crypto';
// PostgreSQL jsonb canonical text for the bounded integer/string DTOs used here.
export function canonical(value) {
  if (Array.isArray(value)) return '[' + value.map(canonical).join(', ') + ']';
  if (value !== null && typeof value === 'object') return '{' + Object.keys(value).sort((a,b) => Buffer.byteLength(a)-Buffer.byteLength(b) || Buffer.compare(Buffer.from(a),Buffer.from(b)))
    .map(k => JSON.stringify(k)+': '+canonical(value[k])).join(', ') + '}';
  if (typeof value === 'number' && !Number.isSafeInteger(value)) throw Error('Unbounded number');
  return JSON.stringify(value);
}
export const digest = value => createHash('sha256').update(canonical(value)).digest('hex');
export function recover(headers, checkpoint = null) {
  let revision = checkpoint?.revision ?? -1, previous = checkpoint?.hash ?? 'genesis', state = checkpoint?.state ?? null;
  const rows = new Map((checkpoint?.rows ?? []).map(r=>[r.entity+'\0'+r.key,r.value]));
  if (checkpoint) {
    if (!Array.isArray(checkpoint.rows) || checkpoint.rows.length !== checkpoint.row_count) throw Error('Incomplete checkpoint');
    const ordered=[...checkpoint.rows].sort((a,b)=>Buffer.compare(Buffer.from(a.entity),Buffer.from(b.entity)) || Buffer.compare(Buffer.from(a.key),Buffer.from(b.key)));
    if (digest({owner:checkpoint.owner,revision:checkpoint.revision,hash:checkpoint.hash,state:checkpoint.state,rows:ordered})!==checkpoint.content_hash) throw Error('Checkpoint digest mismatch');
  }
  for (const h of headers) {
    if (h.version !== 2 || h.revision !== revision+1 || h.previous_hash !== previous || h.rows.length !== h.row_count) throw Error('Gap or incompatible audit');
    const ordered=[...h.rows].sort((a,b)=>Buffer.compare(Buffer.from(a.entity),Buffer.from(b.entity)) || Buffer.compare(Buffer.from(a.key),Buffer.from(b.key)));
    const hash=digest({owner:h.owner,revision:h.revision,kind:h.kind,input:h.input,state:h.state,rows:ordered,previous});
    if(hash!==h.hash) throw Error('Audit digest mismatch');
    for(const row of ordered) rows.set(row.entity+'\0'+row.key,row.value);
    state=h.state; previous=hash; revision=h.revision;
  }
  return {revision,hash:previous,state,rows};
}
