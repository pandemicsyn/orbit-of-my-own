import { defineConfig } from 'astro/config';

// Give the Pages build a prefix such as /orbit-of-my-own. Leave unset for a domain root.
export default defineConfig({
  base: process.env.ORBIT_BASE || '/',
  output: 'static',
  trailingSlash: 'always',
  devToolbar: { enabled: false },
  // Keep the shared math and geometry code in its own cacheable chunk.
  vite: {
    build: {
      rolldownOptions: {
        output: {
          codeSplitting: {
            groups: [{ name: 'three-core', test: /three\.core\.js$/ }],
          },
        },
      },
    },
  },
});
