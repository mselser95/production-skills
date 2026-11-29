// The local origin and the projects of the gallery's browser tier, in ONE place (the config, the shared pre-flight and the specs read it).
// The ports are the gallery's own: they do not collide with the ports of any other app's browser tier (the web app uses 4173-4175).
export const HOST = '127.0.0.1';
export const APP_PORT = 4183;
/** Reserved, and nothing listens on it: the shared pre-flight (preflight.ts, a byte-for-byte copy) keeps these two ports free as well. */
export const API_PORT = 4184;
/** Reserved, see API_PORT. */
export const NOKEY_PORT = 4185;
export const APP_ORIGIN = `http://${HOST}:${APP_PORT}`;

/** The four projects: ONE engine in three viewport classes under the light scheme, plus the narrow width under the dark one (the theme ships both palettes). */
export const PROJECT_DEFS = [
  { name: 'narrow', width: 360, scheme: 'light' },
  { name: 'medium', width: 768, scheme: 'light' },
  { name: 'wide', width: 1280, scheme: 'light' },
  { name: 'narrow-dark', width: 360, scheme: 'dark' },
] as const;

export type ProjectName = (typeof PROJECT_DEFS)[number]['name'];

/**
 * Which projects run which spec file (a file not named here runs in every project). The state check (overflow, accessibility scan, console and
 * request guards) of EVERY row runs in all four projects (rows.spec.ts); the checks of rendered geometry and computed style run where the
 * answer can differ: the focus ring in both schemes (its contrast depends on the palette), direction and the rest at one width (their result does not depend on width or scheme).
 */
export const SPEC_PROJECTS: Readonly<Record<string, readonly ProjectName[]>> = {
  'focus.spec.ts': ['narrow', 'narrow-dark'],
  'rtl.spec.ts': ['narrow'],
  'target-size.spec.ts': ['narrow'],
  'media.spec.ts': ['narrow'],
  'index.spec.ts': ['narrow'],
};

/** The state labels of the tier, a CLOSED list: `settled(page, label)` takes one of these (an accessibility exception may name only these). */
export const STATES = ['index', 'row'] as const;
export type StateLabel = (typeof STATES)[number];
