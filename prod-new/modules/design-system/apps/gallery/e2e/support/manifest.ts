import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

// The rows the app renders, as `scripts/manifest.ts` wrote them when the config loaded (the runner config). Read at collection time:
// one test per row. A missing, unreadable or empty list stops the run with the reason, never an empty tier that passes.
export interface ManifestRow {
  readonly component: string;
  readonly state: string;
  readonly id: string;
  readonly file: string;
}

export const MANIFEST_PATH = fileURLToPath(new URL('../../.e2e-out/manifest.json', import.meta.url));

export function readManifest(): ManifestRow[] {
  let parsed: unknown;
  try {
    parsed = JSON.parse(readFileSync(MANIFEST_PATH, 'utf8'));
  } catch (e) {
    throw new Error(`no row manifest at ${MANIFEST_PATH} (the config writes it when it loads): ${e instanceof Error ? e.message : String(e)}`, { cause: e });
  }
  const rows: unknown = typeof parsed === 'object' && parsed !== null ? Reflect.get(parsed, 'rows') : undefined;
  if (!Array.isArray(rows) || rows.length === 0) throw new Error(`the row manifest ${MANIFEST_PATH} lists no rows: the gallery found nothing to check`);
  return rows as ManifestRow[];
}

/** One registered docs page, as `scripts/manifest.ts` wrote it. */
export interface ManifestPage {
  readonly section: string;
  readonly slug: string;
  readonly title: string;
}

/** The docs pages of the manifest. Same refusal as the rows: missing, unreadable or empty stops the run. */
export function readPages(): ManifestPage[] {
  let parsed: unknown;
  try {
    parsed = JSON.parse(readFileSync(MANIFEST_PATH, 'utf8'));
  } catch (e) {
    throw new Error(`no manifest at ${MANIFEST_PATH} (the config writes it when it loads): ${e instanceof Error ? e.message : String(e)}`, { cause: e });
  }
  const pages: unknown = typeof parsed === 'object' && parsed !== null ? Reflect.get(parsed, 'pages') : undefined;
  if (!Array.isArray(pages) || pages.length === 0) throw new Error(`the manifest ${MANIFEST_PATH} lists no docs pages`);
  return pages as ManifestPage[];
}

/** The two-way check, as LISTS: every address of `expected` is in `have` as many times as in `expected`, and the reverse. A page registered twice is a problem, not a quiet duplicate. Returns the problems (empty = in step). */
export function diffPages(have: readonly ManifestPage[], expected: readonly ManifestPage[]): string[] {
  const id = (p: ManifestPage): string => `${p.section}/${p.slug}`;
  const count = (list: readonly ManifestPage[]): Map<string, number> => list.reduce((m, p) => m.set(id(p), (m.get(id(p)) ?? 0) + 1), new Map<string, number>());
  const h = count(have);
  const e = count(expected);
  const problems: string[] = [];
  for (const x of e.keys()) if (!h.has(x)) problems.push(`registered page ${x} is missing from the manifest`);
  for (const [x, n] of h) {
    if (!e.has(x)) problems.push(`manifest entry ${x} has no page`);
    if (n > 1) problems.push(`manifest entry ${x} is registered ${n} times`);
  }
  for (const [x, n] of e) if (n > 1) problems.push(`page ${x} is in the page lists ${n} times`);
  return problems;
}
