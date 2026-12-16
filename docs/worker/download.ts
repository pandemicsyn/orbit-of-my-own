import { mac, releases, repository } from '../src/lib/orbit.ts';

// Match the release script, including point releases such as v0.1.0-beta.20.1.
// Rebuild every target here. No input URL or request parameter becomes a redirect.
const tagPattern =
  /^v((?:0|[1-9]\d*)(?:\.(?:0|[1-9]\d*)){2}(?:-(alpha|beta|rc)\.[1-9]\d*(?:\.[1-9]\d*)?)?)$/;

function installer(tag: string) {
  const match = tagPattern.exec(tag);
  if (!match) return;
  const [, version, channel] = match;
  const name = 'An-Orbit-of-My-Own-' + version + '-macOS.dmg';
  return { version, channel, name, url: releases + '/download/v' + version + '/' + name };
}

interface Release {
  tag_name: string;
  draft: boolean;
  published_at: string;
  assets: { name: string; browser_download_url: string; state: string; size: number }[];
}

async function metadata(url: string) {
  // Share upstream lookups between the version label and both direct links.
  const options = {
    headers: { 'User-Agent': 'Orbit-of-My-Own-downloads' },
    // Accept only a direct 2xx response. Workers expose 3xx in manual mode.
    redirect: 'manual' as const,
    signal: AbortSignal.timeout(3500),
    cf: { cacheEverything: true, cacheTtlByStatus: { '200': 120, '300-599': -1 } },
  };
  const response = await fetch(url, options);
  if (!response.ok) throw new Error('Release lookup failed: ' + response.status);
  return response;
}

async function latestInstaller() {
  try {
    // GitHub's /latest endpoint skips prereleases. A public list also lets us
    // skip a new release while its installer is still uploading.
    const response = await metadata(
      'https://api.github.com/repos/' + repository + '/releases?per_page=10',
    );
    const list: Release[] = await response.json();
    if (!Array.isArray(list)) throw new Error('Invalid release list');
    let newest: ReturnType<typeof installer>;
    let published = 0;
    for (const release of list) {
      const time = Date.parse(release?.published_at);
      if (
        release?.draft !== false ||
        !Number.isFinite(time) ||
        time <= published ||
        !Array.isArray(release.assets)
      )
        continue;
      const dmg = installer(release.tag_name);
      if (
        dmg &&
        release.assets.some(
          (asset) =>
            asset?.state === 'uploaded' &&
            asset.size > 0 &&
            asset.name === dmg.name &&
            asset.browser_download_url === dmg.url,
        )
      ) {
        newest = dmg;
        published = time;
      }
    }
    return newest;
  } catch {
    // The game's Sparkle feed lists verified uploads newest first and
    // remains available when the public API is rate limited.
    const response = await metadata('https://pandemicsyn.github.io/orbit-of-my-own/appcast.xml');
    const xml = await response.text();
    for (const [, url] of xml.matchAll(/<enclosure\s+[^>]*?\burl="([^"]+)"/g)) {
      const dmg = installer(url.split('/').at(-2) ?? '');
      if (dmg?.url === url) return dmg;
    }
  }
}

export default {
  async fetch(request: Request) {
    const path = new URL(request.url).pathname;
    if (path !== mac && path !== mac + '.json') return new Response(null, { status: 404 });
    if (request.method !== 'GET' && request.method !== 'HEAD') {
      return new Response(null, { status: 405, headers: { Allow: 'GET, HEAD' } });
    }

    const dmg = await latestInstaller().catch(() => undefined);
    const headers = { 'Cache-Control': 'no-store' };
    if (path === mac + '.json') {
      if (!dmg) return new Response(null, { status: 503, headers });
      const body = JSON.stringify({ version: dmg.version, channel: dmg.channel });
      return new Response(request.method === 'HEAD' ? null : body, {
        headers: { ...headers, 'Content-Type': 'application/json' },
      });
    }
    return new Response(null, {
      status: 302,
      headers: { ...headers, Location: dmg?.url ?? releases },
    });
  },
};
