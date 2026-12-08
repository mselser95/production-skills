// provenance: candidate; ttl: 2027-06-30; subject: every Maestro flow names the app by its bundle id, uses no script, and taps or asserts only testIDs that exist in the source (a flow that points at a missing id is red); the fake API answers the recorded fixtures
import { readFileSync, readdirSync } from 'node:fs';
import { join } from 'node:path';
import { respond } from '../e2e/fake-api.ts';

const APP = join(__dirname, '..');
const FLOWS = join(APP, 'e2e', 'maestro');
const flows = readdirSync(FLOWS).filter((n) => n.endsWith('.yaml')).sort();

function walk(dir: string): string[] {
  return readdirSync(dir, { withFileTypes: true }).flatMap((e) => (e.isDirectory() ? walk(join(dir, e.name)) : [join(dir, e.name)]));
}
const sourceIds = new Set(
  walk(join(APP, 'src'))
    .flatMap((p) => [...readFileSync(p, 'utf8').matchAll(/testID(?:=|:\s*)["'`{]+([a-z0-9-]+)["'`]/g)].map((m) => m[1] ?? '')),
);
const app = JSON.parse(readFileSync(join(APP, 'app.json'), 'utf8')) as { expo: { ios: { bundleIdentifier: string }; android: { package: string } } };

describe('maestro flows (parsed, never run here)', () => {
  it('there are flows, and the source has testIDs to point at', () => {
    expect(flows.length).toBeGreaterThanOrEqual(4);
    expect(sourceIds.size).toBeGreaterThanOrEqual(8);
  });

  it.each(flows)('%s: bundle id, no script, only testIDs of the source', (name) => {
    const text = readFileSync(join(FLOWS, name), 'utf8');
    expect(text).toMatch(new RegExp(`^appId: ${app.expo.android.package.replace(/\./g, '\\.')}$`, 'm'));
    expect(app.expo.ios.bundleIdentifier).toBe(app.expo.android.package);
    expect(text).not.toMatch(/runScript|evalScript|runFlow|openLink|copyTextFrom|setLocation|addMedia/);
    expect(text.split('\n---\n').length).toBe(2);
    const ids = [...text.matchAll(/^\s*(?:- )?id:\s*["']?([A-Za-z0-9_-]+)["']?\s*$/gm)].map((m) => m[1] ?? '');
    expect(ids.length).toBeGreaterThan(0);
    for (const id of ids) expect(sourceIds).toContain(id);
  });
});

describe('the fake API of the device lane', () => {
  it('ready: the recorded 200; flaky: the recorded 502 once, then the 200; down: the 502 always; any other path: 404', () => {
    expect(respond('ready', '/accounts/4821', 1).status).toBe(200);
    expect(JSON.parse(respond('ready', '/accounts/4821', 1).body)).toMatchObject({ displayName: 'Operating account', balance: { amount: '1234567.8900', currency: 'EUR' } });
    expect([1, 2, 3].map((n) => respond('flaky', '/accounts/4821', n).status)).toEqual([502, 200, 200]);
    expect([1, 2].map((n) => respond('down', '/accounts/4821', n).status)).toEqual([502, 502]);
    expect(respond('ready', '/accounts/1', 1).status).toBe(404);
  });
});
