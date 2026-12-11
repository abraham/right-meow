import { defineConfig } from 'astro/config';

export default defineConfig({
  output: 'static',
  site: process.env.ASTRO_SITE || 'https://right-meow.app',
  ...(process.env.ASTRO_BASE ? { base: process.env.ASTRO_BASE } : {}),
  build: {
    assets: '_astro',
  },
});
