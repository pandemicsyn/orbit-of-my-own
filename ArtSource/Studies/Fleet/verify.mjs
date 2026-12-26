// Run after bundle.mjs. Inline images keep canvases readable on file://.
import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

const url = process.argv[2] ? pathToFileURL(resolve(process.argv[2])) :
  new URL('../../../build/verification/Fleet/Fleet.html',import.meta.url);

async function checkArt(id) {
  const m = Fleet.byId[id], plate = Plates[id], art = await ShipArt.load(id);
  const [l,t,r,b] = plate.box, w = r-l, h = b-t;
  function pixels(fit,cut) {
    const c = ShipArt.render(id,art,fit,cut);
    if (c.width !== w || c.height !== h) throw Error(id + ' changed frame');
    const data = c.getContext('2d').getImageData(0,0,w,h).data;
    c.width = 0;
    return data;
  }
  const base = pixels(Fleet.stock), deck = pixels(Fleet.stock,true);
  const changed = (a,b,i) => Math.abs(a[i]-b[i]) + Math.abs(a[i+1]-b[i+1]) +
    Math.abs(a[i+2]-b[i+2]) + Math.abs(a[i+3]-b[i+3]) > 64;
  const masks = {}, counts = new Set();
  const seats = Ceres.stands[id].slice(2);
  for (const [x,y] of seats) {
    if (base[(Math.round(w*x)+w*y)*4+3] < 192) throw Error(id + ' stand misses frame at ' + x);
  }
  // Measure each part alone before requiring the two masks to be disjoint.
  const slots = fit => Number(fit.system !== 'stock') + Number(fit.utility !== 'stock');
  for (const fit of Fleet.all(m).sort((a,b) => slots(a)-slots(b))) {
    const {system,utility} = fit;
    const name = [id,system,utility].join('/');
    const exterior = pixels(fit), interior = pixels(fit,true);
    const mask = new Uint8Array(w*h), combined = slots(fit) === 2;
    let count = 0, drift = 0;
    for (let j=0, i=0; j<w*h; j++, i+=4) {
      const alpha = exterior[i+3];
      if (alpha > 128 && (j%w < 6 || j%w >= w-6 || j < 6*w || j >= w*(h-6))) throw Error(name + ' clipped');
      if (Math.abs(alpha-interior[i+3]) > 64) throw Error(name + ' cutaway changes silhouette');
      if (changed(deck,base,i) && changed(deck,interior,i)) drift++;
      if (changed(base,exterior,i)) { mask[j] = 1; count++; }
      if (combined && masks[system][j]+masks[utility][j] !== mask[j]) throw Error(name + ' mounts conflict');
    }
    // Fractional edges where a cut meets a painted sill can blend a few pixels.
    if (drift > 40) throw Error(name + ' changes ' + drift + ' pixels in the pressure section');
    if (slots(fit) === 1) masks[system === 'stock' ? utility : system] = mask;
    if (slots(fit) && count < 12000) throw Error(name + ' missing artwork');
    counts.add(count);
    if (id === 'tern') {
      const a = Fleet.quote(m,fit), b = Tern.describe(fit);
      for (const key of ['hold','fuel','rate','cost','rigging']) {
        if (a[key] !== b[key]) throw Error(name + ' diverges from Tern study for ' + key);
      }
    }
  }
  if (counts.size !== 9) throw Error(id + ' needs nine distinct builds');
}

const browser = await createRequire(import.meta.url)('playwright').chromium.launch();
try {
  const page = await browser.newPage({ viewport:{width:1280,height:800} });
  const errors = [];
  page.on('pageerror', e => errors.push(e.message));
  page.on('request', r => { if (/^https?:/.test(r.url())) errors.push(r.url()); });
  const ready = () => page.waitForSelector('#workshop[aria-busy=false]');
  await page.goto(url.href,{timeout:60000});
  await ready();
  const models = await page.evaluate(() => Fleet.models.map(m => m.id));
  assert.equal(await page.textContent('#name'),'Petrel');
  assert.equal(models.length,18);
  assert.equal(new Set(models).size,models.length);
  let rooms = 0;
  for (const id of models) {
    await page.locator('[data-ship=' + id + ']').click();
    await ready();
    assert.equal(await page.isVisible('#error'),false,id);
    await page.evaluate(checkArt,id);
    rooms += await page.evaluate(id => {
      const m = Fleet.byId[id], $ = s => document.querySelector(s);
      const click = s => $(s).click();
      const expect = (value,key) => { if (!value) throw Error(id + ': ' + key); };
      for (const [i,fit] of Fleet.all(m).entries()) {
        const q = Fleet.quote(m,fit);
        click('[data-view=grid]');
        click('#grid button:nth-child(' + (i+1) + ')');
        expect($('#system [aria-pressed=true]').dataset.part === fit.system,'system');
        expect($('#utility [aria-pressed=true]').dataset.part === fit.utility,'utility');
        expect($('#caption').textContent === q.title,'caption');
        expect($('#cost').textContent === Fleet.credits(q.cost),'cost');
        expect(+$('#hold').textContent === q.hold && +$('#fuel').textContent === q.fuel,'capacity');
        expect($('#rate').textContent === q.rate + '%','fuel rate');
        expect($('#crew').textContent.includes(q.seats ? q.seats + ' passenger' : 'Cargo only'),'cabin capacity');
      }
      click('[data-view=deck]');
      for (const [i,room] of Plates[id].rooms.entries()) {
        click('#pins button:nth-child(' + (i+1) + ')');
        expect($('#caption').textContent === room.title && $('#room-note').textContent === room.note,'room');
        click('#rooms button');
      }
      click('[data-view=hull]');
      click('#stages button');
      expect($('#cost').textContent === '0','stock');
      click('#stages button:last-child');
      expect($('#system [aria-pressed=true]').dataset.part === m.systems[2],'preferred system');
      click('[data-view=berth]');
      return Plates[id].rooms.length;
    },id);
    await page.waitForSelector('[data-view=berth][aria-pressed=true]');
    assert.equal(await page.textContent('#measure span'),'Ceres · Mining One');
  }
  for (const width of [1366,1024,834,728,390,360]) {
    await page.setViewportSize({width,height:834});
    for (const view of ['deck','grid','berth','hull']) {
      await page.click('[data-view=' + view + ']');
      assert.equal(await page.evaluate(() => document.body.scrollWidth <= innerWidth),true,width + ' ' + view);
    }
    await page.click('#fleet');
    for (const layout of ['scale','builder']) {
      await page.click('button[data-layout=' + layout + ']');
      assert.equal(await page.locator('#shelf canvas').count(),models.length);
      assert.equal(await page.evaluate(() => document.body.scrollWidth <= innerWidth),true,width + ' ' + layout);
    }
    await page.click('[data-profile=massif]');
    await ready();
  }
  await page.click('#expand');
  await page.click('#show-stock');
  await page.click('#section-switch');
  assert.match(await page.textContent('#big-title'),/Stock · Cutaway/);
  await page.click('#dock-switch');
  await page.waitForSelector('#dock-switch[aria-pressed=true]');
  await page.keyboard.press('Escape');
  await page.keyboard.press('ArrowRight');
  await ready();
  assert.equal(await page.textContent('#name'),'Pipit');
  assert.equal(await page.getAttribute('#system [aria-pressed=true]','data-part'),'longwing');
  await page.click('#quote');
  assert.equal(await page.isVisible('#invoice'),true);
  await page.evaluate(() => {
    for (const b of document.querySelectorAll('[data-ship]')) b.click();
    document.querySelector('[data-ship=petrel]').click();
  });
  await ready();
  assert.match(await page.textContent('#caption'),/Hadal/);
  await page.evaluate(() => { location.hash = 'pipit/deck/dart/fuel'; });
  await page.waitForSelector('#interior:not([hidden])');
  await ready();
  assert.equal(await page.textContent('#name'),'Pipit');
  assert.equal(await page.textContent('#cost'),'4,250');
  assert.deepEqual(errors,[]);
  console.log(models.length + ' ships · ' + models.length*9 + ' refits · ' + rooms +
    ' rooms · Ceres supports · 6 viewport widths · offline');
} finally {
  await browser.close();
}
