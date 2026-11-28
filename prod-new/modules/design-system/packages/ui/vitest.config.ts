import { defineConfig } from 'vitest/config';

// Component tests run in a DOM emulation (jsdom) that needs no browser download. The test files use only standard
// DOM and Testing Library APIs, so the same files can move to vitest browser mode by changing this file alone.
export default defineConfig({
  test: {
    environment: 'jsdom',
    setupFiles: ['./test/setup.ts'],
    include: ['src/**/*.test.{ts,tsx}', 'test/**/*.test.{ts,tsx}'],
  },
});
