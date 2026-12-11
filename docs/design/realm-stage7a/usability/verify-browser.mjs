import { fileURLToPath } from 'node:url';
const { chromium } = await import(process.env.PLAYWRIGHT_MODULE || 'playwright');
import { mkdir, writeFile } from 'node:fs/promises';
import assert from 'node:assert/strict';
const out=fileURLToPath(new URL('.',import.meta.url));
await mkdir(out,{recursive:true});
const browser=await chromium.launch({headless:true,executablePath:process.env.CHROME_EXECUTABLE});
const ctx=await browser.newContext(); const page=await ctx.newPage(); const results=[], errors=[];
page.on('pageerror',e=>errors.push(e.message));
const key='carpe-acta.dev.realm.v1', url='http://127.0.0.1:4175/__realm-preview';
await page.goto(url);
for(const locale of ['en','sr-Latn']) for(const theme of ['light','dark']) for(const width of [1440,390,320]) {
 await page.setViewportSize({width,height:900}); await page.emulateMedia({colorScheme:theme});
 await page.evaluate(({locale,key})=>{localStorage.setItem('carpe-acta-locale',locale);localStorage.removeItem(key);},{locale,key}); await page.reload();
 const label=locale==='en'?'Local village save':'Lokalno čuvanje sela';
 const saved=locale==='en'?'Saved locally':'Sačuvano lokalno';
 await page.getByRole('status',{name:label}).getByText(saved,{exact:true}).waitFor();
 const panel=page.locator('.realm-save'), exportButton=page.getByRole('button',{name:locale==='en'?'Export recovery copy':'Izvezi kopiju za oporavak'});
 assert.equal(await exportButton.isVisible(),false);
 const height=(await panel.boundingBox()).height; assert.ok(height<=60,`compact height ${height}`);
 await panel.scrollIntoViewIfNeeded(); await page.screenshot({path:`${out}/saved-${locale}-${theme}-${width}.png`});
 const summary=panel.locator('summary'); await summary.focus(); await page.keyboard.press('Enter'); assert.equal(await exportButton.isVisible(),true);
 const download=page.waitForEvent('download'); await exportButton.click(); await download;
 for(const reason of ['unsupported','invalid']) {
  const raw=reason==='unsupported'?'{"version":99,"keep":"original"}':'{broken';
  await page.evaluate(({key,raw})=>localStorage.setItem(key,raw),{key,raw}); await page.reload();
  await page.getByText(locale==='en'?'Recovery required':'Potreban je oporavak',{exact:true}).waitFor();
  assert.equal(await panel.getByRole('button').count(),1); assert.equal(await exportButton.isVisible(),true);
  assert.equal(await page.getByRole('button',{name:locale==='en'?'Complete':'Završi',exact:true}).isDisabled(),true);
  assert.equal(await page.evaluate(key=>localStorage.getItem(key),key),raw);
  assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth),width);
  await panel.scrollIntoViewIfNeeded(); await page.screenshot({path:`${out}/${reason}-${locale}-${theme}-${width}.png`});
 }
 results.push({locale,theme,width,savedHeight:height,keyboardExport:true,unsupportedPreserved:true,invalidPreserved:true,noOverflow:true});
}
assert.deepEqual(errors,[]); await writeFile(`${out}/browser-results.json`,JSON.stringify({results,errors},null,2)); await browser.close(); console.log(JSON.stringify(results));
