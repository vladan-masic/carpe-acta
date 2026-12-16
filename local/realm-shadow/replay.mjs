import { digest, recover } from '../realm-capture/recovery.mjs';
// Bounded transport, O(number of distinct projection rows) reconstruction memory.
// A trusted owner + final hash/revision manifest must be supplied separately.
export class Replay {
  constructor(checkpoint=null){Object.assign(this,recover([],checkpoint));this.owner=checkpoint?.owner??null;}
  page(headers){
    if(headers.length>16)throw Error('Replay page exceeds bound');
    for(const h of headers){
      if(this.owner!==null&&h.owner!==this.owner)throw Error('Recovery owner mismatch');
      this.owner=h.owner;
      if(h.version!==2||h.revision!==this.revision+1||h.previous_hash!==this.hash||h.rows.length!==h.row_count||h.row_count>128)throw Error('Audit gap or limit');
      const rows=[...h.rows].sort((a,b)=>Buffer.compare(Buffer.from(a.entity),Buffer.from(b.entity))||Buffer.compare(Buffer.from(a.key),Buffer.from(b.key)));
      if(digest({owner:h.owner,revision:h.revision,kind:h.kind,input:h.input,state:h.state,rows,previous:this.hash})!==h.hash)throw Error('Audit digest mismatch');
      for(const row of rows)this.rows.set(row.entity+'\0'+row.key,row.value);
      this.state=h.state;this.hash=h.hash;this.revision=h.revision;
    }
  }
  finish({owner,hash,revision}){if(owner!==this.owner||hash!==this.hash||revision!==this.revision)throw Error('Untrusted or incomplete manifest');return this;}
}
