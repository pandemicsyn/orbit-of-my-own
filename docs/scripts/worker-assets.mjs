import { copyFile, mkdir, readFile, readdir, stat } from 'node:fs/promises';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const publicFiles = fileURLToPath(new URL('../public/', import.meta.url));
const out = fileURLToPath(new URL('../worker-dist/', import.meta.url));
const html = await readFile(join(out, 'index.html'), 'utf8');

// Use the rendered page as the manifest for game media. Leave concept art,
// other prototypes, and unused files outside the public deployment.
const files = new Set([
  'licenses/archivo.txt',
  'licenses/inter.txt',
  'licenses/fraunces.txt',
  'licenses/ibm-plex-mono.txt',
]);
for (const [, path] of html.matchAll(/\s(?:src|href|data-full)="\/([^"]+)"/g)) {
  if (path === 'download/mac') continue;
  if (path.startsWith('_astro/')) {
    await stat(join(out, path));
    continue;
  }
  if (
    path.includes('..') ||
    !/^(?:(?:art|screens)\/[\w-]+\.webp|orbit\.svg)$/.test(path)
  ) {
    throw new Error('Unexpected public asset in the landing page — ' + path);
  }
  files.add(path);
}
for (const path of files) {
  await mkdir(dirname(join(out, path)), { recursive: true });
  await copyFile(join(publicFiles, path), join(out, path));
}
const pages = (await readdir(out, { recursive: true })).filter((path) => path.endsWith('.html'));
if (
  pages.length !== 1 ||
  pages[0] !== 'index.html' ||
  html.includes('<audio') ||
  !html.includes('id="game-master"') ||
  (html.match(/href="\/download\/mac"/g) || []).length !== 2 ||
  !html.includes('data-release="/download/mac.json"') ||
  html.includes('/releases/download/') ||
  (html.match(/data-full=/g) || []).length !== 12
) {
  throw new Error('Expected only First Ship, with the gallery, Game Master and download.');
}
console.log('Checked one public page and copied ' + files.size + ' assets and licenses.');
