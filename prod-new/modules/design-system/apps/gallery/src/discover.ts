import type { ReactElement } from 'react';
import { rowId } from './routes.ts';

// Rows are DISCOVERED, never listed here: the glob below takes every `*.rows.tsx` file of the ui package's test directory at build time, so a
// component whose rows file is added to the package appears in the gallery with no edit in this app. (The pattern is pinned by the suite
// `scripts/tests/ds-gallery-selftest.sh`, which also checks the directory it names exists and holds rows files.)
const modules = import.meta.glob<unknown>('../../../packages/ui/test/rows/*.rows.tsx', { eager: true });

export interface GalleryRow {
  readonly component: string;
  readonly state: string;
  readonly id: string;
  /** The rows file the row came from (its base name). */
  readonly file: string;
  readonly render: () => ReactElement;
}

type RowLike = { readonly component: string; readonly state: string; readonly render: (spy: (name: string) => () => void) => ReactElement };

const isRowLike = (v: unknown): v is RowLike =>
  typeof v === 'object' && v !== null && typeof Reflect.get(v, 'component') === 'string' && typeof Reflect.get(v, 'state') === 'string' && typeof Reflect.get(v, 'render') === 'function';

// A callback prop a row passes a spy for: here it does nothing (the gallery checks rendering, not behaviour).
const noSpy = (): (() => void) => () => undefined;

/** Every row of every rows file, in file order. Throws on a rows file with no `rows` list, a row of the wrong shape, or two rows with one address. */
export function discover(mods: Readonly<Record<string, unknown>> = modules): GalleryRow[] {
  const out: GalleryRow[] = [];
  const seen = new Set<string>();
  for (const [path, mod] of Object.entries(mods).sort(([a], [b]) => (a < b ? -1 : 1))) {
    const file = path.slice(path.lastIndexOf('/') + 1);
    const rows: unknown = typeof mod === 'object' && mod !== null ? Reflect.get(mod, 'rows') : undefined;
    if (!Array.isArray(rows) || rows.length === 0) throw new Error(`${file}: no non-empty \`rows\` list exported`);
    for (const r of rows as unknown[]) {
      if (!isRowLike(r)) throw new Error(`${file}: a row is not { component, state, render }`);
      const id = rowId(r.state);
      const key = `${r.component}/${id}`;
      if (id === '' || seen.has(key)) throw new Error(`${file}: the row ${JSON.stringify(r.state)} of ${r.component} has no unique address (${key})`);
      seen.add(key);
      out.push({ component: r.component, state: r.state, id, file, render: () => r.render(noSpy) });
    }
  }
  return out;
}
