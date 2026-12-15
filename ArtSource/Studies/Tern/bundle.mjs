// Optional. Bundle the study into a single HTML file without modifying its assets.
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const local = path => new URL(path, import.meta.url);
const read = name => readFileSync(local(name), 'utf8');
const output = local('../../../build/verification/Tern/');
const html = read('index.html')
  .replace(/<link rel="stylesheet" href="([\w.-]+\.css)">/g,
    (_, css) => '<style>\n' + read(css) + '\n</style>')
  .replace(/<script src="([\w.-]+\.js)"><\/script>/g,
    (_, js) => '<script>\n' + read(js) + '\n</script>')
  .replace(/src="(Art\/[\w.-]+\.png)"/g,
    (_, png) => 'src="data:image/png;base64,' + readFileSync(local(png)).toString('base64') + '"');
if (/\b(?:href|src)="(?!data:)/.test(html)) throw Error('Unbundled dependency');
mkdirSync(output, { recursive: true });
const result = new URL('Tern.html', output);
writeFileSync(result, html);
console.log(fileURLToPath(result));
