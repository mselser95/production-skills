import react from '@vitejs/plugin-react';
import { defineConfig } from 'vite';
import { rowsSupportStub } from './rows-support-stub.ts';

// Source maps are off: a production bundle ships no map. The stub plugin is explained in its own file (rows-support-stub.ts).
export default defineConfig({
  plugins: [rowsSupportStub(), react()],
  build: { sourcemap: false },
});
