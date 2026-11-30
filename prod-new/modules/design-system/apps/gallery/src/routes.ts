// The address of one row: `/?c=<component>&row=<row id>&dir=<ltr|rtl>`. The row id is the row's state text as a slug. Pure functions: the
// app, the manifest script, the unit tests and the browser specs all use these, so there is one grammar.

export type Dir = 'ltr' | 'rtl';

export function rowId(state: string): string {
  return state
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '');
}

export function rowUrl(component: string, id: string, dir: Dir = 'ltr'): string {
  return `/?${new URLSearchParams({ c: component, row: id, dir }).toString()}`;
}

export type Route = { readonly kind: 'index' } | { readonly kind: 'row'; readonly component: string; readonly id: string; readonly dir: Dir } | { readonly kind: 'bad'; readonly why: string };

/** `search` is `location.search`. No parameters: the index. `c` and `row` together: a row. Anything else is `bad` (never guessed at). */
export function parseRoute(search: string): Route {
  const q = new URLSearchParams(search);
  const c = q.get('c');
  const row = q.get('row');
  const dir = q.get('dir') ?? 'ltr';
  if (c === null && row === null) return { kind: 'index' };
  if (c === null || row === null || c === '' || row === '') return { kind: 'bad', why: 'a row needs both c and row' };
  if (dir !== 'ltr' && dir !== 'rtl') return { kind: 'bad', why: `dir must be ltr or rtl, got ${JSON.stringify(dir)}` };
  return { kind: 'row', component: c, id: row, dir };
}
