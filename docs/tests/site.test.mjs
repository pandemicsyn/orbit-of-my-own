import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

const dist = fileURLToPath(new URL('../dist/', import.meta.url));
const base = (process.env.ORBIT_BASE || '').replace(/\/$/, '') + '/';
const read = (slug) => readFileSync(join(dist, slug, 'index.html'), 'utf8');
const concepts = ['freeport', 'atlas', 'manifest', 'wire'];

function checkAsset(url) {
  assert.ok(url.startsWith(base), 'Missing base path on ' + url);
  const path = url.slice(base.length);
  assert.ok(
    existsSync(join(dist, path, path.endsWith('/') ? 'index.html' : '')),
    'Missing file ' + path,
  );
}

test('the comparison page links to each design', () => {
  const html = read('');
  for (const slug of concepts) assert.ok(html.includes('href="' + base + slug + '/"'));
});

for (const slug of ['', ...concepts]) {
  const html = read(slug);
  test((slug || 'index') + ' has working navigation and assets', () => {
    const ids = Array.from(html.matchAll(/\sid="([^"]+)"/g), (m) => m[1]);
    assert.equal(new Set(ids).size, ids.length, 'duplicate id');
    for (const [, url] of html.matchAll(/\s(?:href|src|data-full|data-image)="([^"]+)"/g)) {
      if (url.startsWith('#')) assert.ok(ids.includes(url.slice(1)), 'Missing anchor ' + url);
      else if (url.startsWith('/')) checkAsset(url);
      else assert.match(url, /^https:\/\//);
    }
  });
  if (slug)
    test(slug + ' offers the same Mac build, game captures and agent examples', () => {
      const links = Array.from(html.matchAll(/href="([^"]+\.dmg)"/g), (m) => m[1]);
      assert.ok(links.length >= 1);
      const build = links[0].match(
        /^https:\/\/github\.com\/pandemicsyn\/orbit-of-my-own\/releases\/download\/v([^/]+)\/An-Orbit-of-My-Own-(.+)-macOS\.dmg$/,
      );
      assert.ok(build);
      assert.equal(build[1], build[2]);
      if (process.env.ORBIT_VERSION) assert.equal(build[1], process.env.ORBIT_VERSION);
      assert.equal(new Set(links).size, 1);
      assert.ok((html.match(/data-full="/g) || []).length >= 4);
      assert.equal((html.match(/data-idea="/g) || []).length, 5);
      for (const client of ['ChatGPT', 'Codex', 'OpenCode']) assert.ok(html.includes(client));
    });
}

test('every story choice leads to an ending with an illustration', () => {
  const chapters = JSON.parse(read('wire').match(/<script [^>]*id="chapters"[^>]*>(.+?)<\/script>/s)[1]);
  const visited = new Set(),
    endings = new Set();
  function walk(i, trail = []) {
    assert.ok(!trail.includes(i), 'story loop at ' + i);
    const chapter = chapters[i];
    assert.ok(chapter, 'missing scene ' + i);
    checkAsset(chapter.src);
    visited.add(i);
    if (!chapter.choices.length) endings.add(i);
    else assert.equal(chapter.choices.length, 2);
    for (const [label, next] of chapter.choices) {
      assert.ok(label.trim());
      walk(next, [...trail, i]);
    }
  }
  walk(0);
  assert.equal(visited.size, chapters.length);
  assert.equal(endings.size, 3);
});

test('Atlas has one poster per planet and Freeport audio requires a click', () => {
  assert.equal((read('atlas').match(/data-image="/g) || []).length, 3);
  assert.match(read('freeport'), /<audio [^>]*preload="none"/);
  assert.doesNotMatch(read('freeport'), /<audio [^>]*autoplay/);
});

test('First Ship offers a print and night edition with motion controls', () => {
  const page = read('manifest');
  assert.match(page, /data-theme-toggle/);
  assert.match(page, /prefers-color-scheme: dark/);
  assert.match(page, /data-motion/);
  for (const id of ['pipit', 'cicada', 'petrel']) assert.ok(page.includes('/art/' + id + '.webp'));
});

test('First Ship has twelve full-size screenshots across three chapters', () => {
  const page = read('manifest');
  const screenshots = Array.from(page.matchAll(/data-full="([^"]+)"/g), (match) => match[1]);
  assert.equal(screenshots.length, 12);
  assert.equal(new Set(screenshots).size, screenshots.length);
  for (const url of screenshots) assert.ok(page.includes(url.replace('.webp', '-sm.webp')));
  for (const chapter of ['first', 'trade', 'yard']) {
    assert.ok(page.includes('data-chapter="' + chapter + '"'));
    assert.equal(page.split('data-category="' + chapter + '"').length - 1, 4);
  }
});

test('the public design stays silent', () => {
  assert.doesNotMatch(read('manifest'), /<audio|data-tune|\/radio\/|\.mp3/);
});
