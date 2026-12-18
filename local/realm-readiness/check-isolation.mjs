import assert from 'node:assert/strict';
import { readFileSync,readdirSync,statSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
const git=(...args)=>execFileSync('git',args,{encoding:'utf8'}).trim();
const files=dir=>readdirSync(dir).flatMap(n=>{const p=dir+'/'+n;return statSync(p).isDirectory()?files(p):[p]});
assert.equal(git('branch','--show-current'),'codex/realm-production-readiness-local');
assert.equal(git('rev-parse','HEAD'),'cfc1c393035e45133707ba3c4a12ea4a7cc29b75');
assert.equal(git('diff','--name-only','HEAD'),'','Existing tracked files changed');
assert.equal(git('diff','--cached','--name-only'),'');
assert.equal(git('ls-files','--others','--exclude-standard','src','supabase/migrations','package.json','package-lock.json'),'');
for(const path of [...files('src'),...files('dist')].filter(x=>/\.(ts|tsx|js|css|html|sql)$/.test(x)))assert(!/realm_checkpoint|realm_shadow|realm_source_api|realm_source_write_v2|realm-readiness/.test(readFileSync(path,'utf8')),path);
for(const path of [...files('local/realm-readiness'),...files('docs/design/realm-stage8b4')]){
 assert(/\.(sql|py|mjs|sh|md|json|txt)$/.test(path),'Unexpected artifact '+path);
 assert(!/-----BEGIN (?:[A-Z]+ )?PRIVATE KEY-----|sb_secret_[A-Za-z0-9]+|gh[pousr]_[A-Za-z0-9]{20,}|eyJ[A-Za-z0-9_-]{15,}\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+/.test(readFileSync(path,'utf8')),'Credential '+path);
}
const manifest=JSON.parse(readFileSync('docs/design/realm-stage8b4/draft-sources.json','utf8'));
const hash=p=>createHash('sha256').update(readFileSync(p)).digest('hex');
for(const [path,digest] of Object.entries(manifest.sources))assert.equal(hash(path),digest,path);
assert.equal(hash('local/realm-readiness/migrations/202612160001_trusted_shadow_DRAFT.sql'),manifest.draftSha256);
const draft=readFileSync('local/realm-readiness/migrations/202612160001_trusted_shadow_DRAFT.sql','utf8');
assert(!/CREATE ROLE (?:anon|authenticated|service_role)|LOGIN NOINHERIT|test-fault|synthetic_|install_fixture|enqueue_fixture|capture_authenticator|worker_login|INSERT INTO auth.users/.test(draft));
assert(draft.includes("'focus-parent:'"));assert(!draft.includes('row_count<=1000'));
assert(!/supabase (?:db|migration|link)|DATABASE_URL|PGPASSWORD/.test(readFileSync('local/realm-readiness/run-local.sh','utf8')));
assert.equal(readdirSync('/tmp').filter(x=>/^carpe-realm8(?:b1|b2|b3|b4)?\./.test(x)).length,0,'Disposable cluster remains');
console.log('PASS: base/branch, no staged or tracked changes, production SQL/dependencies/app unchanged, no app bundle imports, pinned draft inputs, no fixture roles/data or credentials in draft, no temporary DB artifacts.');
