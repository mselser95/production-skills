// provenance: candidate; ttl: 2027-06-30; subject: the browser floor the README states is COMPUTED from the CSS features the shipped stylesheets use (a feature in no list fails, naming the stylesheet), and the README sentence equals the computed one
// @vitest-environment node
import { readFileSync, readdirSync } from 'node:fs';
import { dirname, join, relative } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { BROWSERS, FLOOR_TABLE, REFUSED_TABLE, UNIVERSAL, computeFloor, featuresOf, floorSentence, unlistedFeatures } from './browser-floor.ts';
import type { FloorRow } from './browser-floor.ts';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const src = join(root, 'src');
const walk = (dir: string): string[] => readdirSync(dir, { withFileTypes: true }).flatMap((d) => (d.isDirectory() ? walk(join(dir, d.name)) : [join(dir, d.name)]));
const files = walk(src);
const sheets = files.filter((f) => f.endsWith('.css')).sort().map((f) => ({ name: relative(root, f), css: readFileSync(f, 'utf8') }));
const readme = readFileSync(join(root, 'README.md'), 'utf8');
const used = new Set(sheets.flatMap((s) => [...featuresOf(s.css)]));

describe('the features the stylesheets use are all accounted for', () => {
  it('there are stylesheets to walk (every component has one)', () => {
    expect(sheets.length).toBeGreaterThanOrEqual(8);
  });

  it('every property, value function, pseudo, at-rule and media feature of every stylesheet is in the table or in the universal list', () => {
    expect(sheets.flatMap((s) => unlistedFeatures(s.name, s.css))).toEqual([]);
  });

  it('a feature in no list is a finding that names the stylesheet and the feature (so a new feature forces a decision)', () => {
    const css = '.ds-x { container-type: inline-size; width: clamp(1rem, 2vw, 3rem); }\n.ds-x:has(a) { color: color-mix(in srgb, red, blue); }\n@container (min-width: 10px) { .ds-x { color: red; } }\n@media (min-width: 5px) { .ds-x { color: red; } }';
    const out = unlistedFeatures('Ghost.css', css);
    for (const feature of ['container-type', 'width', 'clamp()', ':has()', 'color-mix()', '@container', '@media (min-width)']) expect(out.join('\n'), feature).toContain(`Ghost.css: the CSS feature \`${feature}\``);
    expect(unlistedFeatures('Ghost.css', '.ds-x { display: flex; gap: var(--ds-space-inline-sm); }')).toEqual([]);
  });

  it('the collector reads what a sheet uses: properties, custom properties, functions, pseudos, at-rules, media features, the pinned property: value pair', () => {
    const css = '.a:focus-visible::placeholder, .a:is(.b) { --_x: 1; inset-inline-start: calc(var(--_x) * 2); overflow-wrap: anywhere; }\n@keyframes k { to { transform: rotate(1turn); } }\n@media (forced-colors: active) and (prefers-reduced-motion: reduce) { .a[x] { color: red; } }';
    expect([...featuresOf(css)].sort()).toEqual(
      ['::placeholder', ':focus-visible', ':is()', '@keyframes', '@media', '@media (forced-colors)', '@media (prefers-reduced-motion)', 'attribute selector', 'calc()', 'color', 'custom property', 'inset-inline-start', 'overflow-wrap', 'overflow-wrap: anywhere', 'rotate()', 'transform', 'var()'].sort(),
    );
    expect(featuresOf('.a { overflow-wrap: break-word; }').has('overflow-wrap: anywhere')).toBe(false);
  });

  it('the package imports no stylesheet from outside itself (the theme is the consumer\'s: the components name its tokens with var() and import none of its CSS), so there is no theme stylesheet to walk', () => {
    const outside: string[] = [];
    for (const f of files.filter((x) => /\.(ts|tsx)$/.test(x))) {
      for (const m of readFileSync(f, 'utf8').matchAll(/(?:import|from)\s*(?:[^'"\n]*?\s)?['"]([^'"]+\.css)['"]/g)) {
        const target = join(dirname(f), m[1] ?? '');
        if (!target.startsWith(src)) outside.push(`${relative(root, f)}: ${m[1] ?? ''}`);
      }
    }
    expect(outside).toEqual([]);
  });
});

describe('the tables', () => {
  const rowsOf = (table: readonly FloorRow[]) => table.map((r) => r.feature);

  it('every table row is used by a shipped stylesheet (no padding), and none of the refused features is', () => {
    expect(FLOOR_TABLE.filter((r) => !used.has(r.feature)).map((r) => r.feature)).toEqual([]);
    expect(REFUSED_TABLE.filter((r) => used.has(r.feature)).map((r) => r.feature)).toEqual([]);
  });

  it('no feature is listed twice, in the table, the refused table or the universal list', () => {
    const all = [...rowsOf(FLOOR_TABLE), ...rowsOf(REFUSED_TABLE), ...UNIVERSAL.map((r) => r.feature)];
    expect(all.filter((f, i) => all.indexOf(f) !== i)).toEqual([]);
  });

  it('every row names its role, a note (what breaks for required, the fallback for an enhancement) and a source that is `unverified` or a dated verification', () => {
    for (const r of [...FLOOR_TABLE, ...REFUSED_TABLE]) {
      expect(['required', 'enhancement'], r.feature).toContain(r.role);
      expect(r.note.trim().length, `${r.feature}: note`).toBeGreaterThan(10);
      expect(r.source, r.feature).toMatch(/^(unverified|verified: \d{4}-\d{2}-\d{2})$/);
      for (const b of BROWSERS) expect(r[b] === null || (typeof r[b] === 'number' && (r[b] ?? 0) > 0), `${r.feature} ${b}`).toBe(true);
    }
  });

  it('the universal rule holds: every universal feature shipped, in each browser, at or before the computed floor of that browser', () => {
    const floor = computeFloor(FLOOR_TABLE, used);
    const late: string[] = [];
    for (const r of UNIVERSAL) for (const b of BROWSERS) if (floor[b].version !== null && r[b] > floor[b].version) late.push(`${r.feature} (${b} ${String(r[b])} > floor ${String(floor[b].version)}): it belongs in FLOOR_TABLE`);
    expect(late).toEqual([]);
  });
});

describe('the floor is computed, and the README states the computed numbers', () => {
  const floor = computeFloor(FLOOR_TABLE, used);

  it('is the per-browser maximum over the required rows, and each number names the feature that sets it', () => {
    for (const b of BROWSERS) {
      const required = FLOOR_TABLE.filter((r) => r.role === 'required' && used.has(r.feature));
      const max = Math.max(...required.map((r) => r[b] ?? 0));
      expect(floor[b].version, b).toBe(max);
      expect(floor[b].setBy.length, `${b}: some feature sets it`).toBeGreaterThan(0);
      for (const f of floor[b].setBy) expect(required.find((r) => r.feature === f)?.[b], `${b} ${f}`).toBe(max);
    }
  });

  it('an enhancement row never moves the floor, and a required row downgraded to an enhancement does (the computation reads the role)', () => {
    const newest = FLOOR_TABLE.filter((r) => r.role === 'enhancement').map((r) => r.chrome ?? 0);
    expect(Math.max(...newest)).toBeGreaterThan(floor.chrome.version ?? 0); // accent-color (93) is newer than the floor and still does not set it
    const downgraded = FLOOR_TABLE.map((r) => (r.feature === ':is()' ? { ...r, role: 'enhancement' as const } : r));
    expect(computeFloor(downgraded, used).chrome.version).not.toBe(floor.chrome.version);
    const upgraded = FLOOR_TABLE.map((r) => (r.feature === 'accent-color' ? { ...r, role: 'required' as const } : r));
    expect(computeFloor(upgraded, used).chrome.version).toBe(93);
  });

  it('a required feature no stable release has gives no floor for that browser (and says so)', () => {
    // the null is made here: no shipped row has one (the forced-colours query gained a Safari version when the table was checked against the published data)
    const table = FLOOR_TABLE.map((r) => (r.feature === '@media (forced-colors)' ? { ...r, role: 'required' as const, safari: null } : r));
    const out = computeFloor(table, used);
    expect(out.safari.version).toBeNull();
    expect(floorSentence(out)).toContain('Safari none (`@media (forced-colors)`)');
  });

  it('the README contains the computed sentence, word for word', () => {
    expect(readme, `the README must contain exactly:\n${floorSentence(floor)}`).toContain(floorSentence(floor));
  });

  it('the README names no logical corner radius (no stylesheet uses one) and says where the table is', () => {
    expect(readme).not.toContain('logical corner radii');
    expect(readme).toContain('`test/browser-floor.ts`');
    expect([...used].filter((f) => /^border-(start|end)-(start|end)-radius$/.test(f))).toEqual([]);
  });
});
