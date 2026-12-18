import { DatabaseSync } from 'node:sqlite';
import { createHash } from 'node:crypto';
import { digest,canonical } from '../realm-capture/recovery.mjs';
const order=(a,b)=>Buffer.compare(Buffer.from(a.entity),Buffer.from(b.entity))||Buffer.compare(Buffer.from(a.key),Buffer.from(b.key));
// Disk-backed normalized projection. The caller supplies a separately trusted manifest hash.
// Neither hashes nor this local verifier provide authenticity against a compromised DB administrator.
export class Recovery {
 constructor(path,manifest=null,trustedHash=null){
  if(manifest&&(digest(manifest.document)!==manifest.hash||trustedHash!==manifest.hash||manifest.document.format!==3||manifest.document.pageSize!==32))throw Error('Untrusted manifest');
  this.db=new DatabaseSync(path);this.db.exec('PRAGMA cache_size=-2048; PRAGMA temp_store=FILE; CREATE TABLE cells(entity TEXT,key TEXT,value TEXT,PRIMARY KEY(entity,key)) WITHOUT ROWID');
  this.put=this.db.prepare('INSERT INTO cells VALUES(?,?,?) ON CONFLICT(entity,key) DO UPDATE SET value=excluded.value');
  this.page=0;this.rows=0;this.previous='genesis';this.last=null;this.manifest=manifest;this.ready=!manifest;
  this.revision=-1;this.auditHash='genesis';this.state=null;this.owner=manifest?.document.owner;
 }
 checkpoint(page){
  if(Buffer.byteLength(canonical(page))>600128)throw Error('Unbounded checkpoint page');
  const {hash,...doc}=page,m=this.manifest.document;
  if(this.ready||digest(doc)!==hash||doc.build!==m.build||doc.owner!==m.owner||doc.target!==m.target||doc.format!==3||doc.number!==this.page||doc.previous!==this.previous||doc.rows.length>32||doc.terminal!==(this.page===m.pageCount-1))throw Error('Checkpoint page mismatch');
  this.db.exec('BEGIN');
  try{for(const r of doc.rows){if(this.last&&order(this.last,r)>=0)throw Error('Reordered or duplicate checkpoint row');this.put.run(r.entity,r.key,canonical(r.value));this.last=r;}this.db.exec('COMMIT');}catch(e){this.db.exec('ROLLBACK');throw e;}
  this.rows+=doc.rows.length;this.page++;this.previous=hash;
  if(doc.terminal){if(this.page!==m.pageCount||this.rows!==m.rowCount||this.previous!==m.root)throw Error('Incomplete checkpoint');this.ready=true;this.revision=m.target;this.auditHash=m.logHash;this.state=m.state;}
 }
 audit(headers){
  if(!this.ready||headers.length>16)throw Error('Incomplete checkpoint or unbounded audit page');
  for(const h of headers){
   if(h.version!==2||h.revision!==this.revision+1||h.previous_hash!==this.auditHash||h.rows.length!==h.row_count||h.rows.length>128||(this.owner&&h.owner!==this.owner))throw Error('Audit order or owner mismatch');
   const rows=[...h.rows].sort(order);
   if(digest({owner:h.owner,revision:h.revision,kind:h.kind,input:h.input,state:h.state,rows,previous:this.auditHash})!==h.hash)throw Error('Audit digest mismatch');
   this.db.exec('BEGIN');try{for(const r of rows)this.put.run(r.entity,r.key,canonical(r.value));this.db.exec('COMMIT');}catch(e){this.db.exec('ROLLBACK');throw e;}
   this.owner=h.owner;this.revision=h.revision;this.auditHash=h.hash;this.state=h.state;
  }
 }
 finish(anchor){
  if(!this.ready||anchor.owner!==this.owner||anchor.revision!==this.revision||anchor.hash!==this.auditHash)throw Error('Recovery is incomplete');
  const hash=createHash('sha256');let count=0;
  for(const row of this.db.prepare('SELECT entity,key,value FROM cells ORDER BY entity COLLATE BINARY,key COLLATE BINARY').iterate()){hash.update(canonical(row)+'\n');count++;}
  return {revision:this.revision,hash:this.auditHash,state:this.state,count,cellsHash:hash.digest('hex')};
 }
 close(){this.db.close();}
}
