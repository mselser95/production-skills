import vue from '@vitejs/plugin-vue';
import { defineConfig, loadEnv } from 'vite';

// No `envPrefix` here, on purpose: the default (`VITE_`) is the whole exposure policy, and test/guard.test.ts refuses the key.
// Source maps are off: a production bundle ships no map and no `sourceMappingURL` comment. The plugin compiles every template at build
// time, so the bundle holds the runtime-only build of Vue (no template compiler, nothing that evaluates a string as code).
// The one extra plugin writes the API ORIGIN (never the path, never a credential) into the page's Content-Security-Policy, so the policy
// allows exactly the one server the build was given.
export default defineConfig(({ mode }) => {
  const raw = loadEnv(mode, process.cwd(), 'VITE_')['VITE_API_BASE_URL'];
  let origin = '';
  try {
    origin = raw === undefined || raw === '' ? '' : new URL(raw).origin;
  } catch {
    origin = '';
  }
  return {
    plugins: [vue(), { name: 'csp-connect-origin', transformIndexHtml: (html: string) => html.replaceAll('__CSP_CONNECT_ORIGIN__', origin === 'null' ? '' : origin) }],
    build: { sourcemap: false },
  };
});
