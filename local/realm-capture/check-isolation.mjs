import assert from 'node:assert/strict';
import { readFileSync, readdirSync, statSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
const files=dir=>readdirSync(dir).flatMap(name=>{const p=dir+'/'+name;return statSync(p).isDirectory()?files(p):[p];});
const source=files('src').filter(p=>/\.(ts|tsx)$/.test(p)).map(p=>readFileSync(p,'utf8')).join('\n');
assert(!/realm-capture|realm-authority|realm_source_api|realm8_api/.test(source));
const bundle=files('dist').filter(p=>/\.(js|html|css|sql)$/.test(p));
for(const p of bundle)assert(!/realm_source_api|realm8_api|capture_authenticator|realm_source_owner/.test(readFileSync(p,'utf8')),p);
const changed=execFileSync('git',['diff','--name-only','HEAD'],{encoding:'utf8'}).trim();
assert.equal(changed,'','Existing tracked files changed; review isolation before proceeding');
const migration='supabase/migrations/202612120001_realm_account.sql';
assert.equal(readFileSync(migration,'utf8'),execFileSync('git',['show','b2a566125ef1cf94dd208f0105194b3dde18f478:'+migration],{encoding:'utf8'}));
const runner=readFileSync('local/realm-capture/run-local.sh','utf8');
assert(!runner.includes('202612120001_realm_account'));assert(!/supabase (db|migration)|DATABASE_URL|PGPASSWORD|https?:\/\//.test(runner));
for(const p of files('local/realm-capture')){
 assert(/\.(sql|mjs|sh|md)$/.test(p),'Unexpected artifact '+p);
 const s=readFileSync(p,'utf8');assert(!/-----BEGIN (?:[A-Z]+ )?PRIVATE KEY-----|sb_secret_[A-Za-z0-9]+|gh[pousr]_[A-Za-z0-9]{20,}|postgres(?:ql)?:\/\//.test(s),'Secret or connection URI '+p);
}
console.log('PASS: capture/authority excluded from source and bundle; tracked production files unchanged; original Realm migration unchanged and absent from runner; local files contain no credentials or database artifacts.');
