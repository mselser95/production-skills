import { defineConfig } from 'vitest/config';
import { rowsSupportStub } from './rows-support-stub.ts';

// The unit tests need no DOM: they read the discovered rows and the route functions, and never render a component.
export default defineConfig({
  plugins: [rowsSupportStub()],
  test: { environment: 'node', include: ['test/**/*.test.ts', 'test/**/*.test.tsx'] },
});
