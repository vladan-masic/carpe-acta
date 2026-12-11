import { readFile, readdir } from 'node:fs/promises';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
const dist = new URL('../dist/assets/', import.meta.url);
const names = await readdir(dist);
const scripts = await Promise.all(names.filter(n => n.endsWith('.js')).map(async name => ({ name, text: await readFile(new URL(name, dist), 'utf8') })));
const output = scripts.map(s => s.text).join('\n');
const realm = scripts.find(s => /^RealmPage-/.test(s.name));
assert.ok(realm, 'Lazy public Realm page missing');
for (const marker of ['/realm', 'carpe-acta.dev.realm.v1', 'carpe-acta.realm-recovery', 'Fictional reward simulator', 'Simulator izmišljenih nagrada', 'sample-task-']) {
  assert.ok(output.includes(marker), `Public Realm content missing: ${marker}`);
}
for (const marker of ['/__realm-preview', '/__tasks-preview', '/__tasks-kanban-preview', 'Visit Japan in spring', 'Build my portfolio website']) {
  assert.ok(!output.includes(marker), `Development preview leaked: ${marker}`);
}
const html = await readFile(new URL('../dist/index.html', import.meta.url), 'utf8');
assert.ok(!html.includes(realm.name), 'Realm must not be eagerly preloaded on the homepage');
const entry = scripts.find(s => /^index-/.test(s.name));
assert.ok(entry && !entry.text.includes('carpe-acta.dev.realm.v1'), 'Realm storage bundled into homepage');
const hash = bytes => createHash('sha256').update(bytes).digest('hex');
const emittedHashes = new Set(await Promise.all(names.map(async name => hash(await readFile(new URL(name, dist))))));
let count = 0;
for (const file of ['artwork.tsx', 'ResourceArtwork.tsx', 'ExplorationArtwork.tsx']) {
  const sourceURL = new URL(`../src/realm/${file}`, import.meta.url);
  const source = await readFile(sourceURL, 'utf8');
  for (const [, path] of source.matchAll(/from '([^']+\.(?:png|webp))'/g)) {
    assert.ok(emittedHashes.has(hash(await readFile(new URL(path, sourceURL)))), `Realm illustration missing: ${path}`);
    count++;
  }
}
const config = JSON.parse(await readFile(new URL('../vercel.json', import.meta.url), 'utf8'));
for (const path of ['/realm', '/realm/']) assert.ok(config.rewrites.some(r => r.source === path && r.destination === '/index.html'), `Missing Vercel rewrite: ${path}`);
const redirects = await readFile(new URL('../dist/_redirects', import.meta.url), 'utf8');
for (const path of ['/realm', '/realm/']) assert.ok(redirects.includes(`${path} /index.html 200`), `Missing Netlify rewrite: ${path}`);
console.log(`Public Realm lazy page, persistent simulation, bilingual labels, ${count} artwork files and direct route rewrites verified; development previews excluded.`);
