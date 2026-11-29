import type { ConfigProblem } from './config.ts';

const TEXT: Record<ConfigProblem, string> = {
  'api-base-url-missing': 'The build has no API address. Set VITE_API_BASE_URL and build again.',
  'api-base-url-invalid': 'The API address in this build is not a usable URL.',
  'api-base-url-insecure': 'The API address in this build is not https, and it is not a local address.',
};

/** Shown instead of the app when the configuration does not validate: visible, and it never echoes the configured value. */
export function StartupError({ problem }: { readonly problem: ConfigProblem }) {
  return (
    <main>
      <h1>The app cannot start</h1>
      <p role="alert">{TEXT[problem]}</p>
    </main>
  );
}
