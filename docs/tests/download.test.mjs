import assert from 'node:assert/strict';
import { test } from 'node:test';
import worker from '../worker/download.ts';

const site = 'https://orbitofmyown.com/download/mac';
const releases = 'https://github.com/pandemicsyn/orbit-of-my-own/releases';
const api = 'https://api.github.com/repos/pandemicsyn/orbit-of-my-own/releases?per_page=10';
const appcast = 'https://pandemicsyn.github.io/orbit-of-my-own/appcast.xml';
const request = (suffix = '', method = 'GET') =>
  worker.fetch(new Request(site + suffix, { method }));

function release(version, day) {
  const name = 'An-Orbit-of-My-Own-' + version + '-macOS.dmg';
  const browser_download_url = releases + '/download/v' + version + '/' + name;
  return {
    tag_name: 'v' + version,
    draft: false,
    published_at: '2026-12-' + day + 'T04:00:00Z',
    assets: [{ name, browser_download_url, state: 'uploaded', size: 1024 }],
  };
}

function expectRedirect(response, url) {
  assert.equal(response.status, 302);
  assert.equal(response.headers.get('location'), url);
  assert.equal(response.headers.get('cache-control'), 'no-store');
  assert.equal(response.body, null);
}

test('the same link follows publication time across beta hotfixes and stable builds', async (t) => {
  const published = [release('0.1.0-beta.20', 15)];
  const lookup = t.mock.method(globalThis, 'fetch', async () => Response.json(published));
  expectRedirect(await request(), published[0].assets[0].browser_download_url);

  published.push(release('0.1.0-beta.20.1', 16), release('0.1.0-beta.19', 14));
  expectRedirect(
    await request('?url=https://example.com/', 'HEAD'),
    published[1].assets[0].browser_download_url,
  );
  assert.deepEqual(await (await request('.json')).json(), {
    version: '0.1.0-beta.20.1',
    channel: 'beta',
  });

  published.push(release('0.1.0', 17));
  expectRedirect(await request(), published[3].assets[0].browser_download_url);
  assert.deepEqual(await (await request('.json')).json(), { version: '0.1.0' });
  for (const {
    arguments: [url, options],
  } of lookup.mock.calls) {
    assert.equal(url, api);
    assert.equal(options.redirect, 'manual');
    assert.equal(options.cf.cacheTtlByStatus['200'], 120);
  }
});

test('drafts, incomplete uploads and unrelated files cannot replace a working Mac installer', async (t) => {
  const available = release('0.1.0-rc.1', 10);
  const invalid = [
    { ...release('0.1.0', 11), draft: true },
    { ...release('0.1.0', 12), published_at: null },
    { ...release('0.1.0', 13), assets: [] },
    release('0.1.0-local', 14),
    release('0.1.0/../../preview', 15),
  ];
  for (const change of [
    { state: 'starting' },
    { size: 0 },
    { name: 'macOS.dmg.sha256' },
    { browser_download_url: 'https://example.com/installer.dmg' },
    { browser_download_url: available.assets[0].browser_download_url },
  ]) {
    const entry = release('0.1.0', 16);
    Object.assign(entry.assets[0], change);
    invalid.push(entry);
  }
  t.mock.method(globalThis, 'fetch', async () => Response.json([...invalid, available]));
  expectRedirect(await request(), available.assets[0].browser_download_url);
});

test('a rate limit uses the first official Mac enclosure from the Sparkle feed', async (t) => {
  const current = release('0.1.0-beta.20.1', 16).assets[0].browser_download_url;
  const old = release('0.1.0-beta.20', 15).assets[0].browser_download_url;
  const feed = [current.replace('github.com', 'example.com'), current + '.sha256', current, old]
    .map((url) => '<item><enclosure url="' + url + '" type="application/octet-stream"/></item>')
    .join('');
  const lookup = t.mock.method(globalThis, 'fetch', async (url) =>
    url === api
      ? new Response(null, { status: 403 })
      : new Response('<rss><channel>' + feed + '</channel></rss>'),
  );
  expectRedirect(await request(), current);
  assert.deepEqual(
    lookup.mock.calls.map((call) => call.arguments[0]),
    [api, appcast],
  );
});

test('an empty public list never resurrects a withdrawn build from the feed', async (t) => {
  const lookup = t.mock.method(globalThis, 'fetch', async () => Response.json([]));
  expectRedirect(await request(), releases);
  assert.equal(lookup.mock.callCount(), 1);
});

test('outages leave a working releases link without displaying a stale version', async (t) => {
  t.mock.method(globalThis, 'fetch', async (url) => {
    if (url === api) return new Response('<html>Bad gateway</html>');
    throw new Error('Timeout');
  });
  expectRedirect(await request(), releases);
  assert.equal((await request('.json')).status, 503);
});

test('unrelated paths and unsupported methods do not look up releases', async (t) => {
  const lookup = t.mock.method(globalThis, 'fetch', async () => Response.json([]));
  assert.equal((await request('/unknown')).status, 404);
  assert.equal((await request('', 'POST')).status, 405);
  assert.equal(lookup.mock.callCount(), 0);
});
