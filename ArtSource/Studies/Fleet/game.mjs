// Export the registered drawings for SpriteKit and SwiftUI. This is an art
// tool only. The game ships the native textures and a typed Swift index.
import { createHash } from 'node:crypto';
import { fixtures } from './fixtures.mjs';
import { createRequire } from 'node:module';
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const file = name => fileURLToPath(new URL(name, import.meta.url));
const bytes = url => Buffer.from(url.split(',')[1], 'base64');
const root = '../../../';
const atlas = root + 'SpaceTrader/Assets.xcassets/';
const diagnostics = process.env.FLEET_DIAGNOSTICS;
const data = src => Object.fromEntries(Object.entries(src).map(([k, url]) =>
  [k, 'data:image/png;base64,' + readFileSync(file(url)).toString('base64')]));

function writeTexture(name, image) {
  const dir = file(atlas + name + '.imageset/');
  const filename = name.replaceAll('.', '_') + '.png';
  mkdirSync(dir, {recursive:true});
  writeFileSync(dir + filename, bytes(image));
  writeFileSync(dir + 'Contents.json', JSON.stringify({
    images:[{filename,idiom:'universal',scale:'1x'}], info:{author:'xcode',version:1}
  }, null, 2) + '\n');
}

// Inventory cards use their own illustration. Never paste one of these
// cells onto a hull. The installed part comes from its registered drawing.
const specialistIcons = ['horizon','salon','sunfoil','coldDeck','highBay'];
async function writeIcons(page) {
  const images = await page.evaluate(async ({sheet,count}) => {
    const source = await ShipArt.loadImage(sheet);
    const size = 512;
    if (source.width !== 3*size || source.height !== 2*size) throw Error('Unexpected parts sheet');
    const tile = ShipArt.canvas(size,size);
    const ctx = tile.getContext('2d');
    return Array.from({length:count}, (_,i) => {
      ctx.clearRect(0,0,size,size);
      ctx.drawImage(source, i%3*size, Math.floor(i/3)*size, size,size, 0,0,size,size);
      return tile.toDataURL();
    });
  }, {...data({sheet:'Art/specialists.png'}), count:specialistIcons.length});
  specialistIcons.forEach((key,i) => writeTexture('system.'+key, images[i]));
}

// Runs offline inside the same canvas renderer as the review plates.
async function extract({id, input, guides, portable}) {
  const {canvas,render,overlay} = ShipArt;
  const model = portable ?? Fleet.byId[id], plate = Plates[id];
  const art = Object.fromEntries(await Promise.all(Object.entries(input).map(
    async ([k, url]) => [k, await ShipArt.loadImage(url)])));
  // A Wire pack travels with each save. Sample all five plates on the
  // same pixel grid before packing to preserve seams and clearances.
  function sample(frame) {
    if (!portable) return frame;
    const out = canvas(frame.width/2, frame.height/2);
    const ctx = out.getContext('2d');
    ctx.imageSmoothingQuality = 'high';
    ctx.drawImage(frame, 0, 0, out.width, out.height);
    return out;
  }
  const stock = sample(render(id,art,Fleet.stock));
  const {width:w,height:h} = stock;
  const [l,t] = plate.box;

  // Fractional registration leaves some fully covered steel and cabin
  // interiors at 252–254 alpha. Make these solid so paint cannot bleed
  // through the deck section. Preserve the antialiased perimeter.
  function png(c) {
    const g = c.getContext('2d');
    const frame = g.getImageData(0,0,c.width,c.height);
    for (let i=3; i<frame.data.length; i+=4) {
      if (frame.data[i]>=250) frame.data[i]=255;
    }
    g.putImageData(frame,0,0);
    return c.toDataURL();
  }

  // The empty ore bins on the earlier landing drawing share the same four
  // ribs. Take only the open tops and register them to the flight drawing.
  // The new keel, fittings and adjustable dock supports stay independent.
  function unloaded() {
    const c = render(id,art,Fleet.stock), g = c.getContext('2d');
    g.setTransform(1,0,0,1,-l,-t);
    g.beginPath();
    const rim = [[485,60],[1582,60],[1582,254],[1620,262],[1620,306],
      [1550,350],[1507,396],[1136,355],[1072,347],[746,311],[670,299],
      [357,260],[339,231],[381,186],[485,141]];
    for (const p of rim) g.lineTo(...p);
    g.closePath();
    g.clip();
    g.globalCompositeOperation = 'copy';
    g.transform(.9975,-.0025,0,1.001,3.5,5);
    g.imageSmoothingQuality = 'high';
    g.drawImage(art.empty,0,0);
    return png(c);
  }

  function layer(key) {
    const frame = canvas(portable ? w*2 : w,portable ? h*2 : h);
    const g = frame.getContext('2d', {willReadFrequently:true});
    g.imageSmoothingQuality = 'high';
    if (id === 'tern') {
      const fit = {...Fleet.stock};
      if (key !== 'deck') fit[model.systems.includes(key) ? 'system' : 'utility'] = key;
      g.drawImage(render(id, {...art,stock:canvas(1,1)},fit,key === 'deck'),0,0);
    } else {
      g.translate(-l,-t);
      for (const part of [plate[key]].flat()) overlay(g,art,part);
    }
    const c = sample(frame);
    const rgba = c.getContext('2d').getImageData(0,0,w,h).data;
    let x = w, y = h, r = 0, b = 0;
    for (let j=0,i=3; j<h; j++) {
      for (let k=0; k<w; k++,i+=4) {
        if (!rgba[i]) continue;
        x = Math.min(x,k); y = Math.min(y,j);
        r = Math.max(r,k+1); b = Math.max(b,j+1);
      }
    }
    if (r<=x || b<=y) throw new Error(id + ' has no ' + key);
    return {key,x,y,w:r-x,h:b-y,c};
  }

  const systems = model.systems.slice(1), utilities = Fleet.utilities.slice(1);
  const tiles = [...systems, ...utilities, 'deck'].map(layer);
  // Try several shelf widths. One-to-one crops need no resampling or gutters.
  function pack(limit) {
    let x=0,y=0,width=0,height=0;
    const rects = {};
    for (const item of tiles.slice().sort((a,b) => b.h-a.h)) {
      if (x+item.w>limit) { x=0; y=height; }
      rects[item.key] = [x,y,item.w,item.h,item.x,item.y];
      x += item.w;
      width = Math.max(width,x);
      height = Math.max(height,y+item.h);
    }
    return {rects,width,height,area:width*height};
  }
  let plan;
  for (let n=Math.max(...tiles.map(i => i.w)); n<=3072; n+=16) {
    const proposal = pack(n);
    if (!plan || proposal.area<plan.area) plan = proposal;
  }
  if (!plan) throw new Error(id + ' has an assembly wider than the atlas limit');
  const sheet = canvas(plan.width,plan.height);
  for (const tile of tiles) {
    const [x,y,dw,dh,sx,sy] = plan.rects[tile.key];
    sheet.getContext('2d').drawImage(tile.c,sx,sy,dw,dh,x,y,dw,dh);
  }
  const {span,rooms,story,system,utility,mounts} = plate;
  const info = {id,w,h,length:model.length,span:span[1]-span[0],story,system,utility,mounts,systems,utilities,
    rooms:rooms.map(r => ({...r,x:r.x-l,y:r.y-t})),berth:Ceres.stands[id],
    sheet:[plan.width,plan.height],rects:plan.rects};
  const result = {info,stock:png(stock),refits:png(sheet)};
  if (id==='massif') result.landed=unloaded();

  if (guides) {
    const ref = canvas(w,h*3), g=ref.getContext('2d');
    g.fillStyle='#0d1c2b';
    g.fillRect(0,0,w,h*3);
    for (let n=0; n<3; n++) {
      const fit = {system:model.systems[n],utility:Fleet.utilities[n]};
      g.drawImage(render(id,art,fit),0,0);
      g.font='22px monospace';
      g.fillStyle='#adffec';
      for (let x=100; x<w; x+=100) for (let y=100; y<h; y+=100) {
        g.fillRect(x-9,y-1,18,2); g.fillRect(x-1,y-9,2,18);
        g.fillText(x,x-18,30); g.fillText(y,3,y);
      }
      g.translate(0,h);
    }
    result.guide=ref.toDataURL();
  }
  return result;
}

function registration(info) {
  const {id,w,h,span,length,story,rooms,system,utility,mounts,systems,utilities,rects,berth} = info;
  const f = fixtures[id];
  if (!f?.hatch || !f.socket || !berth?.length) throw new Error(id + ' needs dock measurements');
  if (mounts.length !== systems.length + utilities.length) throw new Error(id + ' needs a note for each fitting');
  const text = JSON.stringify;
  const point = ([x,y]) => `(${x}.0 / ${w}, ${y}.0 / ${h})`;
  const pads = berth.slice(2).map(([x,y]) => `.init(${x}, ${y}.0 / ${h})`).join(', ');
  const layer = ([u,v,dw,dh,x,y]) => `.init(${u}, ${v}, ${dw}, ${dh}, at: ${x}, ${y})`;
  function part(key, bay, note) {
    if (!f[key]?.length) throw new Error(id + ' needs attachment points for ' + key);
    const name = {freight:'freightRack',fuel:'auxiliaryTank'}[key] ?? key;
    const roots = f[key].map(([x,y]) => `.init(${x}, ${y})`).join(', ');
    return `            .${name}: .init(${text(bay)}, ${text(note)},
                         roots: [${roots}], layer: ${layer(rects[key])})`;
  }
  return `    static let ${id} = Self(
        sheet: "ship.${id}.refits", width: ${w}, height: ${h}, span: ${span}, metres: ${length},
        story: ${text(story)},
        systems: [
${systems.map((key,i) => part(key,system,mounts[i])).join(',\n')}
        ],
        utilities: [
${utilities.map((key,i) => part(key,utility,mounts[systems.length+i])).join(',\n')}
        ],
        deck: ${layer(rects.deck)},
        rooms: [
${rooms.map(r => `            .init(${text(r.title)}, ${r.x}, ${r.y}, ${r.width}, ${text(r.note)})`).join(',\n')}
        ],
        berth: .init(${berth[0]}, ${berth[1]}, hatch: ${point(f.hatch)}, socket: ${point(f.socket)}),
        pads: [${pads}]
    )`;
}

function writeIndex(index) {
  writeFileSync(file(root+'Packages/SpaceTraderKit/Sources/GameContent/FleetArt.swift'),
    `// Generated by ArtSource/Studies/Fleet/game.mjs from the registered source drawings.
// Change plates.js, fixtures.mjs or ceres.js and re-export. No prices or performance data here.
import GameCore

extension ShipDesign.Plan {
${index.map(registration).join('\n\n')}
}
`);

  const path = file('../../asset-manifest.json');
  const manifest = JSON.parse(readFileSync(path));
  const exports = new Map();
  for (const {id,w,h,sheet,story,rooms,systems} of index) {
    const prefix = 'ship.'+id+'.';
    const generationDate = systems.some(part => specialistIcons.includes(part)) ? '2026-12-26'
      : ['narwhal','leviathan'].includes(id) ? '2026-12-16' : '2026-12-15';
    const add = (type, canvas, source, review) => {
      const key = prefix+type;
      const dest = `SpaceTrader/Assets.xcassets/${key}.imageset/${key.replaceAll('.','_')}.png`;
      exports.set(key, {id:key,category:'ship',canvas:canvas.join('x'),region:'shared',file:dest,
        source,alphaUsage:'transparent-cutout',status:'in-game',generationDate,
        promptNotes:'ArtSource/Studies/Fleet/README.md',review});
    };
    const stock = {manta:'Archive/Hulls/ship_manta_docked_v2.png', massif:'Archive/Hulls/ship_massif_docked.png',
      tern:'Studies/Tern/Art/stock.png'}[id] || `Studies/Fleet/Art/${id}/stock.png`;
    add('docked',[w,h],'ArtSource/'+stock,story);
    add('refits',sheet,'ArtSource/Studies/Fleet/game.mjs',
        `Two builder assemblies, two utilities and the pressure section with ${rooms.length} room details.`);
    if (id === 'massif') add('landed',[w,h],'ArtSource/Archive/Hulls/ship_massif_landed.png',
      'Empty bin mouths registered to the flight hull for animated loading.');
  }
  const cards = specialistIcons.map(key => ({
    id:'system.'+key, category:'fitting', canvas:'512x512', region:'shared',
    file:`SpaceTrader/Assets.xcassets/system.${key}.imageset/system_${key}.png`,
    source:'ArtSource/Studies/Fleet/Art/specialists.png', alphaUsage:'transparent-cutout',
    status:'in-game', generationDate:'2026-12-26', promptNotes:'ArtSource/Studies/Fleet/Art/specialists.json',
    review:'Inventory only. A separate registered assembly fits each supported hull.'
  }));
  // Keep older launches in their original groups. The manifest also
  // contains hand-authored scenery records owned by the port pipeline.
  const previous = JSON.stringify(manifest.assets);
  for (const card of cards) exports.set(card.id,card);
  manifest.assets = manifest.assets.map(asset => {
    const replacement = exports.get(asset.id);
    exports.delete(asset.id);
    return replacement ?? asset;
  });
  manifest.assets.push(...exports.values());
  if (JSON.stringify(manifest.assets) !== previous) writeFileSync(path,JSON.stringify(manifest,null,2)+'\n');
}

// This path writes one reviewable pack and leaves the factory lineup,
// Swift index, static art manifest and every existing design unchanged.
async function wirePack(draft, {info,stock,refits}) {
  const sharp = createRequire(import.meta.url)('sharp');
  const {id,system,utility,story,rooms,systems,utilities,rects,mounts,berth} = info;
  const point = ([x,y]) => ({x:Math.round(x/2), y:Math.round(y/2)});
  const tile = ([left,top,width,height,x,y]) => ({left,top,width,height,x,y});
  const f = fixtures[id];
  const parts = {freight:'fitting.freight-rack',fuel:'fitting.auxiliary-tank'};
  const slots = [...systems,...utilities].map((key,i) => ({
    part:parts[key] || key, name:i < systems.length ? system : utility, note:mounts[i],
    roots:f[key].map(point), layer:tile(rects[key])
  }));
  draft.shipDesign.drawing = {
    stock:'exterior', sheet:'assemblies', metres:info.length, story, slots,
    deck:tile(rects.deck),
    rooms:rooms.map(r => ({...r, ...point([r.x,r.y]), width:Math.round(r.width/2)})),
    hatch:point(f.hatch), socket:point(f.socket), pads:berth.slice(2).map(([x,y])=>point([x*info.w*2,y])),
    berthWidth:berth[0], berthBottom:berth[1]
  };
  const otherArt = (draft.assets ?? []).filter(a => !['exterior', 'assemblies'].includes(a.id));
  const plates = await Promise.all([stock,refits].map(async (image,i) => {
    const data = await sharp(bytes(image)).png({palette:true,colours:256,effort:10,dither:0.35}).toBuffer();
    if (data.length > 512*1024) throw new Error('Illustration exceeds 512 KiB');
    return {id:['exterior','assemblies'][i],sha256:createHash('sha256').update(data).digest('hex'),png:data.toString('base64')};
  }));
  draft.assets = [...plates, ...otherArt];
  const json = JSON.stringify(draft,null,2)+'\n';
  if (Buffer.byteLength(json) > 1024*1024) throw new Error('Pack exceeds 1 MiB');
  return json;
}

const index = [];
const browser = await createRequire(import.meta.url)('playwright').chromium.launch();
try {
  const page = await browser.newPage();
  for (const name of ['../Tern/tern.js','catalog.js','plates.js','renderer.js','ceres.js']) {
    await page.addScriptTag({path:file(name)});
  }
  if (process.argv[2] === '--wire') {
    const id = process.argv[3];
    if (!/^[a-z][a-z0-9-]*$/.test(id) || !process.argv[4]) throw new Error('Use --wire id output.json');
    const draft = JSON.parse(readFileSync(file('Art/'+id+'/filing.json')));
    const portable = JSON.parse(readFileSync(file('Art/'+id+'/registration.json')));
    const input = data(await page.evaluate(id => ShipArt.sources(id), id));
    const result = await page.evaluate(extract, {id,input,portable});
    writeFileSync(process.argv[4], await wirePack(draft,result));
    console.log(id, result.info.w, result.info.h, '→', ...result.info.sheet);
    if (diagnostics) {
      writeFileSync(diagnostics+'/'+id+'-stock.png', Buffer.from(draft.assets[0].png,'base64'));
      writeFileSync(diagnostics+'/'+id+'-sheet.png', Buffer.from(draft.assets[1].png,'base64'));
    }
  }
  const sources = process.argv[2] === '--wire' ? [] :
    await page.evaluate(() => Fleet.models.map(m => [m.id,ShipArt.sources(m.id)]));
  if (sources.length) await writeIcons(page);
  for (const [id,src] of sources) {
    if (id === 'massif') src.empty='../../Archive/Hulls/ship_massif_landed.png';
    const result = await page.evaluate(extract, {id,input:data(src),guides:!!diagnostics});
    writeTexture('ship.'+id+'.docked',result.stock);
    writeTexture('ship.'+id+'.refits',result.refits);
    if (result.landed) writeTexture('ship.'+id+'.landed',result.landed);
    if (diagnostics) writeFileSync(diagnostics + '/' + id + '-grid.png', bytes(result.guide));
    index.push(result.info);
    console.log(id, result.info.w, result.info.h, '→', ...result.info.sheet);
  }
} finally {
  await browser.close();
}
if (index.length) writeIndex(index);
if (diagnostics && index.length) writeFileSync(diagnostics + '/index.json', JSON.stringify(index,null,2));
