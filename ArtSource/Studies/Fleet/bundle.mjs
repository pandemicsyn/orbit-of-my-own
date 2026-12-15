// node bundle.mjs                       → self-contained, full PNG masters
// node bundle.mjs --webp                → full resolution WebP
// node bundle.mjs --inline              → smaller, theme-inheriting chat copy
// Only the optional WebP encodes require Playwright and its Chromium build.
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';
import { runInNewContext } from 'node:vm';

const local = name => new URL(name,import.meta.url);
const read = name => readFileSync(local(name),'utf8');
const out = local('../../../build/verification/Fleet/');
const inline = process.argv.includes('--inline');
const webp = inline || process.argv.includes('--webp');
const width = inline ? Number(process.env.PROOF_WIDTH || 840) : 0;

// Use the same source manifest as the renderer, including the reviewed Tern.
const sources = runInNewContext(
  ['catalog.js','renderer.js','ceres.js'].map(read).join('\n') +
  '\nFleet.models.map(m => ShipArt.sources(m.id)).concat(Ceres.sources)'
);
const paths = new Set(sources.flatMap(files => Object.values(files)));
const embedded = {};
let browser, page;
try {
  if (webp) {
    browser = await createRequire(import.meta.url)('playwright').chromium.launch();
    page = await browser.newPage();
  }
  for (const path of paths) {
    const png = readFileSync(local(path));
    const item = {
      width:png.readUInt32BE(16), height:png.readUInt32BE(20),
      data:'data:image/png;base64,' + png.toString('base64')
    };
    if (page) {
      item.data = await page.evaluate(async ({url,limit}) => {
        const img = new Image();
        img.src = url;
        await img.decode();
        const k = limit ? Math.min(1,limit / img.width) : 1;
        const c = document.createElement('canvas');
        c.width = Math.round(img.width*k);
        c.height = Math.round(img.height*k);
        const ctx = c.getContext('2d');
        ctx.imageSmoothingQuality = 'high';
        ctx.drawImage(img,0,0,c.width,c.height);
        return c.toDataURL('image/webp',limit ? .90 : .97);
      }, {url:item.data,limit:width});
    }
    embedded[path] = item;
  }
} finally {
  await browser?.close();
}

const html = read('index.html')
  .replace(' class="standalone"',inline ? '' : ' class="standalone"')
  .replace(/<link rel="stylesheet" href="([\w.-]+\.css)">/g,
    (_, css) => '<style>\n' + read(css) + '\n</style>')
  .replace(/<script src="([\w./-]+\.js)"><\/script>/g,
    (_, js) => '<script>\n' + read(js) + '\n</script>')
  .replace('const embedded = {};',() => 'const embedded = ' + JSON.stringify(embedded) + ';');
if (/<(?:link|script|img)\b[^>]*(?:href|src)="/.test(html) || !html.includes('data:image/')) {
  throw Error('Missing inline artwork or script');
}
mkdirSync(out, {recursive:true});
const target = new URL(inline ? 'Fleet-inline.html' : 'Fleet.html',out);
writeFileSync(target,html);
console.log(fileURLToPath(target), paths.size + ' drawings, ' + (Buffer.byteLength(html)/1048576).toFixed(1) + ' MiB');
