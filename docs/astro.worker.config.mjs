import { defineConfig } from 'astro/config';

// Only the selected landing page has a route in the public build.
export default defineConfig({
  site: process.env.ORBIT_SITE || 'https://orbitofmyown.com',
  srcDir: './worker',
  outDir: './worker-dist',
  publicDir: './worker/static',
  output: 'static',
  trailingSlash: 'always',
});
