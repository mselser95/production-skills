import { afterEach } from 'vitest';
import { cleanup } from '@testing-library/vue';

// Unmount what a test rendered, so one test never sees the previous one's tree.
afterEach(() => {
  cleanup();
});
