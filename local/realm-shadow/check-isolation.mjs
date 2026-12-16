import assert from 'node:assert/strict';
import { readFileSync, readdirSync, statSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
const files=dir=>readdirSync(dir).flatMap(name=>{const path=dir+'/'+name;return statSync(path).isDirectory()?files(path):[path];});
const git=(...args)=>execFileSync('git',args,{encoding:'utf8'}).trim();
assert.equal(git('branch','--show-current'),'codex/realm-shadow-scoring-local');
assert.equal(git('rev-parse','HEAD'),'7fdb83e47e5ee3d30c18ebcbe352e12cfe8c2ed0');
assert.equal(git('diff','--name-only','HEAD'),'','An existing tracked file changed');
assert.equal(git('ls-files','--others','--exclude-standard','src','supabase/migrations','package.json','package-lock.json'),'');
for(const path of [...files('src'),...files('dist')].filter(p=>/\.(ts|tsx|js|css|html|sql)$/.test(p))){
  assert(!/realm_shadow|realm_source_api|realm8_api|realm-shadow|shadow_worker_login/.test(readFileSync(path,'utf8')),path);
}
for(const path of [...files('local/realm-shadow'),...files('docs/design/realm-stage8b3')]){
  assert(/\.(sql|mjs|sh|md|json|txt)$/.test(path),'Unexpected artifact '+path);
  assert(!/-----BEGIN (?:[A-Z]+ )?PRIVATE KEY-----|sb_secret_[A-Za-z0-9]+|gh[pousr]_[A-Za-z0-9]{20,}|postgres(?:ql)?:\/\//.test(readFileSync(path,'utf8')),'Secret or database URI '+path);
}
const runner=readFileSync('local/realm-shadow/run-local.sh','utf8');
assert(!/202612120001_realm_account|supabase (db|migration)|DATABASE_URL|PGPASSWORD|https?:\/\//.test(runner));
assert(runner.includes("listen_addresses=''"));
assert.equal(readFileSync('supabase/migrations/202612120001_realm_account.sql','utf8').trim(),git('show','b2a566125ef1cf94dd208f0105194b3dde18f478:supabase/migrations/202612120001_realm_account.sql'));
assert.equal(readdirSync('/tmp').filter(x=>/^carpe-realm8(?:b2|b3)?\./.test(x)).length,0,'Disposable cluster remains');
console.log('PASS: branch/base, unchanged tracked files and production migrations, no public imports/bundled worker, no credential or DB artifacts, private socket runner, zero remaining disposable clusters.');
