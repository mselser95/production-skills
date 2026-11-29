import react from '@vitejs/plugin-react';
import { defineConfig } from 'vite';

// No `envPrefix` here, on purpose: the default (`VITE_`) is the whole exposure policy, and test/guard.test.ts refuses the key.
// Source maps are off: a production bundle ships no map and no `sourceMappingURL` comment.
export default defineConfig({
  plugins: [react()],
  build: { sourcemap: false },
});
