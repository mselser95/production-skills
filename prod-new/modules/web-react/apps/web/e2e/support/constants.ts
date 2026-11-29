// The three local origins of the browser test tier, in ONE place (the config, the fake API and the specs all read it).
// The app and the fake API are different origins on purpose: the browser must make a real cross-origin request.
export const HOST = '127.0.0.1';
export const APP_PORT = 4173;
export const API_PORT = 4174;
export const NOKEY_PORT = 4175;
export const APP_ORIGIN = `http://${HOST}:${APP_PORT}`;
export const API_ORIGIN = `http://${HOST}:${API_PORT}`;
export const NOKEY_ORIGIN = `http://${HOST}:${NOKEY_PORT}`;
/** The one route the app calls in this slice (`src/main.tsx` fixes the account id). */
export const ACCOUNT_PATH = '/accounts/4821';

/** The four projects of the tier, in ONE place (the config builds them from this list; preflight.ts reads the widths and schemes an accessibility exception may name). ONE engine in three viewport classes under the light scheme, plus the narrow width under the dark one. */
export const PROJECT_DEFS = [
  { name: 'narrow', width: 360, scheme: 'light' },
  { name: 'medium', width: 768, scheme: 'light' },
  { name: 'wide', width: 1280, scheme: 'light' },
  { name: 'narrow-dark', width: 360, scheme: 'dark' },
] as const;
