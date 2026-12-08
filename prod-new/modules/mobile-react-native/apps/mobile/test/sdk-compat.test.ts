// provenance: candidate; ttl: 2027-06-30; subject: every package the Expo SDK pins is at a version the installed SDK accepts (the offline stand-in for `expo install --check`, which refuses to validate offline)
import { readFileSync } from 'node:fs';
import { join } from 'node:path';

const APP = join(__dirname, '..');
const manifest = JSON.parse(readFileSync(join(APP, 'package.json'), 'utf8')) as { dependencies: Record<string, string>; devDependencies: Record<string, string> };
const bundled = JSON.parse(readFileSync(require.resolve('expo/bundledNativeModules.json'), 'utf8')) as Record<string, string>;

function installed(name: string): string {
  return (JSON.parse(readFileSync(require.resolve(`${name}/package.json`, { paths: [APP] }), 'utf8')) as { version: string }).version;
}

/** The SDK's range for a package: `~x.y.z` (same minor, patch at least z) or an exact version. */
export function accepts(range: string, version: string): boolean {
  const [a = 0, b = 0, c = 0] = version.split('.').map(Number);
  const m = /^([~^]?)(\d+)\.(\d+)\.(\d+)$/.exec(range);
  if (m === null) return false;
  const [, op, x, y, z] = m;
  const [X, Y, Z] = [Number(x), Number(y), Number(z)];
  if (op === '') return a === X && b === Y && c === Z;
  if (op === '~') return a === X && b === Y && c >= Z;
  return a === X && (b > Y || (b === Y && c >= Z));
}

describe('Expo SDK compatibility', () => {
  const mine = Object.keys({ ...manifest.dependencies, ...manifest.devDependencies }).filter((n) => n in bundled);

  it('checks the packages that matter (a compat check over nothing proves nothing)', () => {
    for (const n of ['react', 'react-native', 'react-dom', 'expo-secure-store', 'expo-system-ui', 'expo-build-properties', 'react-native-safe-area-context', 'jest-expo']) expect(mine).toContain(n);
  });

  it.each(mine)('%s is a version the SDK accepts', (name) => {
    const range = bundled[name] ?? '';
    expect({ name, version: installed(name), range, ok: accepts(range, installed(name)) }).toMatchObject({ ok: true });
  });

  it('the range check itself: tilde, caret, exact, and a refusal', () => {
    expect(accepts('~58.0.3', '58.0.3')).toBe(true);
    expect(accepts('~58.0.3', '58.0.9')).toBe(true);
    expect(accepts('~58.0.3', '58.1.0')).toBe(false);
    expect(accepts('~58.0.3', '58.0.2')).toBe(false);
    expect(accepts('0.88.1', '0.88.2')).toBe(false);
    expect(accepts('^0.13.0', '0.14.0')).toBe(true);
    expect(accepts('^1.2.0', '2.0.0')).toBe(false);
    expect(accepts('*', '1.0.0')).toBe(false);
  });
});
