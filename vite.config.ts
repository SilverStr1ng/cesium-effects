import { defineConfig } from 'vite';
import { fileURLToPath } from 'node:url';

export default defineConfig({
  base: './',
  define: { CESIUM_BASE_URL: JSON.stringify('cesium/') },
  server: { watch: { ignored: ['**/artifacts/**', '**/docs/**', '**/public/cesium/**'] } },
  build: {
    chunkSizeWarningLimit: 1600,
    rollupOptions: { input: {
      main: fileURLToPath(new URL('./index.html', import.meta.url)),
      neuralCloud: fileURLToPath(new URL('./neural-cloud.html', import.meta.url)),
    } },
  },
});
