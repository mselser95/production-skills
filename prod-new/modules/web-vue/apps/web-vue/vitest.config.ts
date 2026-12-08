import vue from '@vitejs/plugin-vue';
import { defineConfig } from 'vitest/config';

// Rendered-tree tests run in a DOM emulation (jsdom). The app never imports the entry file or the wiring file (the guard test checks that).
export default defineConfig({
  plugins: [vue()],
  test: {
    environment: 'jsdom',
    setupFiles: ['./test/setup.ts'],
    include: ['test/**/*.test.ts'],
    allowOnly: false,
  },
});
