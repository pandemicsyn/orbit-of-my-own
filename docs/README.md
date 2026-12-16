# An Orbit of My Own website

The [public Mac download page](https://orbitofmyown.com/) uses First Ship. The local Astro project also includes three other design studies. Run the commands below in `docs/` with Node.js 22.23.4 or newer and npm.

```sh
npm ci
npm run dev -- --host 127.0.0.1 --port 4350
```

Open [the comparison page](http://127.0.0.1:4350/). The prototypes all point to a real GitHub release. None of the pages connect to a game, run a model or request agent permissions.

| Path | What to try |
| --- | --- |
| `/freeport/` | Hear the optional Callisto transmission and open a full-size game capture. |
| `/atlas/` | Select Saturn, Neptune or Jupiter. Pause motion or use a device without WebGL to see the stills. |
| `/manifest/` | Choose a starting ship, switch themes and browse twelve screenshots. |
| `/wire/` | Try an abbreviated version of [The Family Business](../ORBIT_CAMPAIGNS.md). Back up and try a different ending. |

Each design has a Game Master section with prompts to copy and setup guidance for [ChatGPT desktop and Codex](https://learn.chatgpt.com/docs/extend/mcp?surface=desktop) and [OpenCode](https://opencode.ai/docs/mcp-servers/). Orbit includes its own local MCP helper on Mac. See [the player guide](../ORBIT_MCP.md) for grants, optional agent skills and the differences between sealed and authored work.

## Check a static build

```sh
npm run check
npm test
```

The tests build the site, check local assets, links and the Mac download target, and follow each story branch. Deploy `dist/` at the root of a static host. For a [GitHub Pages project site](https://docs.astro.build/en/guides/deploy/github/), set `ORBIT_BASE` to the path prefix at build time.

```sh
ORBIT_BASE=/orbit-of-my-own npm test
```

Set `ORBIT_VERSION` to the published version without the leading v to point at another Mac DMG. The default version and filename live in [src/lib/orbit.ts](src/lib/orbit.ts). The comparison page is the local entry point. The four landing pages are independent Astro routes.

## Deploy First Ship

Run `npm run deploy` in this directory with Wrangler signed into the owning Cloudflare account. Use `npm run deploy -- --dry-run` to check the build without uploading. The Worker serves First Ship at `orbitofmyown.com` and `www.orbitofmyown.com`, with the bare domain as its canonical URL. The other prototypes stay out of this build.

[Wrangler](wrangler.jsonc) runs `npm run build:worker`. The [public entry](worker/pages/index.astro) reuses the First Ship page. The [asset script](scripts/worker-assets.mjs) copies only the referenced game art, screenshots and font licenses. The output goes to `worker-dist/`. When changing domains, update the routes in Wrangler and set `ORBIT_SITE` to the public HTTPS origin so the canonical URL and link preview follow it. The download continues to use the GitHub release.

The Cloudflare zone has a separate redirect rule, `orbit_website_https`, for the two public hosts. It upgrades HTTP requests to HTTPS on the same host and preserves paths and query strings. A Wrangler deployment does not manage that rule.

## Artwork and recordings

The project’s [artwork terms](../ARTWORK-LICENSE.md) cover the game art. The website uses optimized copies of the shipped starter hulls, six System Wire scenes and Mac gameplay screenshots from the playtest builds. The captain’s license and arrival at Arcadia show the beta.20 guide. First Ship follows the system color scheme and saves an explicit theme choice in browser storage. The ship animation respects Reduce Motion and pauses when the illustration leaves view.

The Freeport button plays the existing `arrive.freeport.1` line from [the radio bank](../SpaceTrader/Audio/Radio/Receiver.json). Sound only plays in response to a click. The Three.js scene uses procedural shading. Static fallback frames come from that scene. The [Freeport painting brief](ART.md) documents the new illustration.

The fonts are local Latin WOFF2 files from Fontsource. The fonts and Three.js have [bundled licenses](public/licenses/).
