// Create the fleet plate and a browsable PDF from the original PNGs, even
// when no portable HTML has been built. No app or web server is involved.
import { mkdirSync, readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';

const path = name => fileURLToPath(new URL(name,import.meta.url));
const data = src => Object.fromEntries(Object.entries(src).map(([k,url]) =>
  [k,'data:image/png;base64,' + readFileSync(path(url)).toString('base64')]));
const out = '../../../build/verification/Fleet/';
mkdirSync(path(out),{recursive:true});
const browser = await createRequire(import.meta.url)('playwright').chromium.launch();
try {
  const page = await browser.newPage({viewport:{width:1600,height:1200},deviceScaleFactor:1.5});
  await page.setContent('<!doctype html><html lang="en"><head><title>Fleet studies · An Orbit of My Own</title></head><body></body></html>');
  await page.addStyleTag({path:path('sheets.css')});
  for (const file of ['../Tern/tern.js','catalog.js','plates.js','renderer.js','ceres.js']) {
    await page.addScriptTag({path:path(file)});
  }
  const sources = await page.evaluate(() => ({
    ship:Fleet.models.map(m => [m.id,ShipArt.sources(m.id)]), port:Ceres.sources
  }));
  await page.evaluate(async port => {
    window.readSet = async src => Object.fromEntries(await Promise.all(Object.entries(src).map(
      async ([k,v]) => [k, await ShipArt.loadImage(v)]
    )));
    window.dock = await readSet(port);
    window.mark = yard => '<svg viewBox="0 0 24 16" aria-hidden="true"><path d="' + yard.mark + '"/></svg>';
    window.number = n => String(n).padStart(2,'0');
    window.metric = (key,value) => '<div><small>' + key + '</small><b>' + value + '</b></div>';
    // A flat backing keeps alpha edges clean when a PDF reader scales the plates.
    window.picture = (src,maxWidth) => {
      const k = Math.min(1,maxWidth/src.width);
      const c = ShipArt.canvas(Math.round(src.width*k),Math.round(src.height*k));
      const g = c.getContext('2d');
      g.imageSmoothingQuality = 'high';
      g.fillStyle = '#132434';
      g.fillRect(0,0,c.width,c.height);
      g.drawImage(src,0,0,c.width,c.height);
      const url = c.toDataURL('image/jpeg',.962);
      c.width = 0;
      src.width = 0;
      return '<img alt="" src="' + url + '">';
    };
    const yards = Object.entries(Fleet.yards);
    const builds = Fleet.models.reduce((total,m) => total + Fleet.all(m).length,0);
    const cover = document.createElement('article');
    cover.id = 'fleet';
    cover.innerHTML = '<header><div class="intro"><small>An Orbit of My Own</small><h1>The civilian fleet</h1></div>' +
      '<div class="datum"><small>Shipyard studies</small><b>' + Fleet.models.length + ' hulls · ' + yards.length +
      ' builders · ' + builds + ' configurations</b></div></header>' +
      '<div id="groups"></div><footer><span>Choose a ship for its cutaway and nine configurations. Lengths are estimates. Profiles are framed individually.</span>' +
      '<b>FLEET INDEX</b></footer>';
    document.body.append(cover);
    for (const [key,yard] of yards) {
      const section = document.createElement('section');
      section.id = key;
      section.style.setProperty('--count',Fleet.models.filter(m => m.builder === key).length);
      section.style.setProperty('--ink',yard.color);
      section.innerHTML = '<h2 class="brand">' + mark(yard) + yard.name + '</h2>';
      document.getElementById('groups').append(section);
    }
  },data(sources.port));
  for (const [id,src] of sources.ship) {
    await page.evaluate(async ({id,src}) => {
      const art = await readSet(src);
      const {parts,byId,models,effect,quote,credits} = Fleet;
      const model = byId[id], plate = Plates[id], yard = model.yard;
      const seq = number(models.indexOf(model)+1);
      const render = (fit,deck=false) => ShipArt.render(id,art,fit,deck);
      const link = document.createElement('a');
      link.href = '#' + id;
      link.className = 'card';
      link.innerHTML = '<div class="number">' + seq + '</div>' + picture(render(Fleet.stock),1050) +
        '<div class="name"><b>' + model.name + '</b><i>' + model.length + ' m</i></div><p>' + model.role + '</p>';
      document.getElementById(model.builder).append(link);

      const page = document.createElement('article');
      page.id = id;
      page.style.setProperty('--ink',yard.color);
      const sample = {system:model.systems[1],utility:'freight'};
      const alt = {system:model.systems[2],utility:'fuel'};
      const crew = model.seats ? '1 captain · ' + model.seats + (model.seats === 1 ? ' passenger' : ' passengers') : '1 captain · Cargo only';
      const stage = render(alt);
      const berth = picture(Ceres.render(id,stage,dock),1250);
      stage.width = 0;
      page.innerHTML = '<header><div class="intro">' + mark(yard) + '<div><small>' + yard.name + '</small><h1>' + model.name +
        '<span>' + model.role + '</span></h1></div></div>' +
        '<div class="datum">' + metric('Length','≈ ' + model.length + ' m') + metric('Hold',model.hold) +
        metric('Fuel tank',model.fuel) + metric('Hull',credits(model.price) + ' cr') + '</div></header>' +
        '<div class="hero"><div class="figure"><small>Cutaway · ' + quote(model,sample).title + '</small>' +
        picture(render(sample,true),1950) + '</div>' +
        '<aside>' + berth + '<div class="tag"><span>Ceres · Mining One</span><span>' + quote(model,alt).title + '</span></div>' +
        '<p>' + plate.story + '</p><div class="legend"><span>' + crew + '</span><span>' + model.service + '</span></div></aside></div>' +
        '<div class="matrix"><div class="label"><small>Utility · ' + plate.utility + '</small></div></div>' +
        '<footer><span>Builder system · ' + plate.system + ' &nbsp; / &nbsp; Each row keeps the same system. Each column keeps the same utility.</span>' +
        '<a href="#fleet"><b>FLEET INDEX &nbsp; / &nbsp; ' + seq + '</b></a></footer>';
      const grid = page.querySelector('.matrix');
      for (const u of Fleet.utilities) {
        const part = parts[u];
        grid.insertAdjacentHTML('beforeend','<div class="label"><b>' + (u === 'stock' ? 'Unfitted' : part.name) +
          '</b><span>' + (effect(part) || 'Empty mounts') + '</span></div>');
      }
      for (const system of model.systems) {
        const part = parts[system];
        grid.insertAdjacentHTML('beforeend','<div class="system"><small>' + (part.type || 'Factory spec') + '</small><b>' +
          part.name + '</b><span>' + (effect(part) || model.hold + ' hold · ' + model.fuel + ' fuel') + '</span></div>');
        for (const utility of Fleet.utilities) {
          grid.insertAdjacentHTML('beforeend','<div class="cell">' + picture(render({system,utility}),860) + '</div>');
        }
      }
      document.body.append(page);
      for (const img of document.images) {
        if (!img.complete) await img.decode();
      }
    },{id,src:data(src)});
  }
  await page.evaluate(async () => {
    await document.fonts.ready;
    for (const img of document.images) {
      if (!img.complete) await img.decode();
      if (!img.naturalWidth) throw Error('Broken image on ' + img.closest('article').id + ' ' + img.src.slice(0,64));
    }
    for (const page of document.querySelectorAll('article')) {
      const area = sel => page.querySelector(sel).getBoundingClientRect();
      if (area('.matrix, #groups').bottom + 12 > area('footer').top) throw Error('Footer overlap on ' + page.id);
      if (page.id !== 'fleet' && area('.figure small').bottom > area('.figure img').top) throw Error('Caption overlap on ' + page.id);
    }
    for (const cell of document.querySelectorAll('article,aside,.hero,.matrix,.card,.cell,.label')) {
      if (cell.scrollHeight > cell.clientHeight+1 || cell.scrollWidth > cell.clientWidth+1) {
        throw Error('Sheet overflow at ' + cell.closest('article').id + ' ' + cell.className +
          ' (' + cell.scrollWidth + '/' + cell.clientWidth + ', ' + cell.scrollHeight + '/' + cell.clientHeight + ')');
      }
    }
  });
  await page.locator('#fleet').screenshot({path:path('Fleet.png')});
  await page.pdf({path:path(out + 'Fleet-sheets.pdf'),preferCSSPageSize:true,printBackground:true,outline:true,tagged:true});
  console.log(path('Fleet.png'),path(out + 'Fleet-sheets.pdf'));
} finally {
  await browser.close();
}
