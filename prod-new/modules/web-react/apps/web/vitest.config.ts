import { defineConfig } from 'vitest/config';

// Rendered-tree tests run in a DOM emulation (jsdom). No plugin is needed: vitest transforms the JSX with the tsconfig's
// `jsx: react-jsx`, and the app never imports the entry file or the wiring file (the guard test checks that).
export default defineConfig({
  test: {
    environment: 'jsdom',
    setupFiles: ['./test/setup.ts'],
    include: ['test/**/*.test.{ts,tsx}'],
  },
});
