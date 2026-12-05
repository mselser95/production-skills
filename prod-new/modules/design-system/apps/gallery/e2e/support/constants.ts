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
 * THE ONE TABLE of the tier's specs: which projects run each spec file, and what a spec makes of the manifest: one test per row for each title in `perRow`
 * (`{c}` the component, `{i}` the row id) and the `fixed` titles once per project. Everything that needs to know the shape of the tier READS this and keeps no table of its
 * own: the config (which spec is ignored in which project), the time limit's count of tests (time-limit.ts), and the suite (scripts/tests/ds-gallery-selftest.sh counts the
 * expected tests and judges the union of a run from it; it has no node, so it parses this block by the strict rule that it is a JSON object in this one template literal).
 * Every spec file of e2e/ must be a key (the suite and a unit test check it), "all" runs in every project. The state check (overflow, accessibility scan, console and request
 * guards) of EVERY row runs in all four projects (rows.spec.ts); the checks of rendered geometry and computed style run where the answer can differ: the focus ring in both
 * schemes (its contrast depends on the palette), direction and the rest at one width (their result does not depend on width or scheme). The titles are the specs' own; the
 * runner's JSON report is compared with them by the suite (a title that drifts fails the union).
 */
export const SPEC_TABLE_JSON = `{
  "rows.spec.ts": { "projects": "all", "perRow": ["{c}: {i} (ltr)"], "fixed": [] },
  "focus.spec.ts": { "projects": ["narrow", "narrow-dark"], "perRow": ["{c}: {i} focus ring"], "fixed": [] },
  "rtl.spec.ts": { "projects": ["narrow"], "perRow": ["{c}: {i} (rtl)"], "fixed": [] },
  "media.spec.ts": { "projects": ["narrow"], "perRow": ["{c}: {i} forced colours"], "fixed": ["reduced motion: every row that animates stops animating"] },
  "docs.spec.ts": { "projects": ["narrow"], "perRow": [], "fixed": ["every registered docs page loads, has one h1, a working skip link and its nav entry marked current", "the docs navigation and the manifest list the same pages", "a DataList sort click changes aria-sort and paging shows the other rows", "a failed Form submit moves the focus to the error summary", "a component page shows its README text after the lazy load", "a README that fails to load shows the section alert and no blank page", "forced colours: a docs page still shows its heading and navigation", "the Tokens page lists one row per token", "the Pagination chevron mirrors in right-to-left text and a nested left-to-right region turns it back"] },
  "index.spec.ts": { "projects": ["narrow"], "perRow": [], "fixed": ["the index links every discovered row, and every rows file of the package contributes", "an address that names no row shows the not-a-row page"] }
}`;

export interface SpecRow {
  readonly projects: 'all' | readonly ProjectName[];
  readonly perRow: readonly string[];
  readonly fixed: readonly string[];
}

/** Parses the table STRICTLY: a JSON object, each entry exactly { projects, perRow, fixed }, every project a real one, every title a non-empty string. */
export function parseSpecTable(json: string, names: readonly string[]): Readonly<Record<string, SpecRow>> {
  const raw: unknown = JSON.parse(json);
  if (typeof raw !== 'object' || raw === null || Array.isArray(raw)) throw new Error('the spec table is not an object');
  const out: Record<string, SpecRow> = {};
  const strings = (v: unknown, what: string): string[] => {
    if (!Array.isArray(v) || !v.every((t) => typeof t === 'string' && t !== '')) throw new Error(`the spec table: ${what} is not a list of non-empty strings`);
    return v as string[];
  };
  for (const [file, row] of Object.entries(raw)) {
    if (!/^[a-z0-9-]+\.spec\.ts$/.test(file)) throw new Error(`the spec table: ${JSON.stringify(file)} is not a spec file name`);
    if (typeof row !== 'object' || row === null || Object.keys(row).sort().join() !== 'fixed,perRow,projects') throw new Error(`the spec table: ${file} must have exactly projects, perRow and fixed`);
    const r = row as Record<string, unknown>;
    const projects = r['projects'] === 'all' ? 'all' : strings(r['projects'], `${file}.projects`);
    if (projects !== 'all') {
      const unknown = projects.filter((p) => !names.includes(p));
      if (projects.length === 0 || unknown.length > 0) throw new Error(`the spec table: ${file} names no project or an unknown one (${unknown.join(', ')})`);
    }
    out[file] = { projects: projects as SpecRow['projects'], perRow: strings(r['perRow'], `${file}.perRow`), fixed: strings(r['fixed'], `${file}.fixed`) };
  }
  return out;
}

export const SPEC_TABLE: Readonly<Record<string, SpecRow>> = parseSpecTable(
  SPEC_TABLE_JSON,
  PROJECT_DEFS.map((p) => p.name),
);

/** Which projects run which spec file, for the specs that do not run in all of them (the config's `testIgnore` and the time limit's count read this; it is derived from the table). */
export const SPEC_PROJECTS: Readonly<Record<string, readonly ProjectName[]>> = Object.fromEntries(
  Object.entries(SPEC_TABLE).flatMap(([file, row]) => (row.projects === 'all' ? [] : [[file, row.projects] as const])),
);

/** The state labels of the tier, a CLOSED list: `settled(page, label)` takes one of these (an accessibility exception may name only these). */
export const STATES = ['index', 'row'] as const;
export type StateLabel = (typeof STATES)[number];
