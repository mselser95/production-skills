// provenance: candidate; ttl: 2027-06-30; subject: the bundle gate refuses secret-looking strings, development-only code, a leaked build variable, a non-Hermes .hbc and a bundle over budget or without a budget
import { HERMES_MAGIC, overBudget, scanBundle, scanCanary } from '../scripts/bundle-rules.ts';

const bytes = (s: string, magic = true): Uint8Array => Uint8Array.from([...(magic ? HERMES_MAGIC : []), ...Buffer.from(s, 'latin1')]);
const rules = (name: string, b: Uint8Array): string[] => scanBundle(name, b).map((x) => x.rule);

describe('scanBundle', () => {
  it('an honest production bundle is clean', () => {
    expect(scanBundle('android/a.hbc', bytes('function token(){} Authorization header password field https://api.example.test/v1'))).toEqual([]);
  });
  it.each([
    ['a private key', '-----BEGIN ' + 'RSA PRIVATE KEY-----'],
    ['an AWS key id', 'AK' + 'IA' + '1234567890ABCDEF'],
    ['a GitHub token', 'gh' + 'p_' + 'a'.repeat(36)],
    ['a bearer credential', 'Bearer ' + 'abcdefghij0123456789abcdef'],
    ['a JWT', 'eyJ' + 'hbGciOiJIUzI1NiJ9.eyJ' + 'zdWIiOiIxMjM0NTY3ODkwIn0.abcdefghij0123'],
    ['a credential in a URL', 'https://user:hunter2@host.example.test/'],
    ['a secret-named public variable', 'EXPO_PUBLIC_' + 'API_TOKEN'],
  ])('refuses %s', (_label, s) => {
    expect(rules('a.hbc', bytes(`x ${s} y`))).toContain('secret');
  });
  it.each(['react-refresh/runtime', '$RefreshReg$', 'react-devtools-core', 'setUpDeveloperTools'])('refuses the development marker %s', (m) => {
    expect(rules('a.js', bytes(m, false))).toContain('dev-module');
  });
  it('a .hbc without the Hermes magic number is refused; a .js is not asked for it', () => {
    expect(rules('a.hbc', bytes('plain javascript', false))).toContain('not-hermes');
    expect(rules('a.js', bytes('plain javascript', false))).not.toContain('not-hermes');
  });
  it('finds a secret packed between two other strings (Hermes stores its strings back to back, so a word boundary is not there)', () => {
    expect(rules('a.hbc', bytes('somename' + 'AK' + 'IA' + '1234567890ABCDEF' + 'nextname'))).toContain('secret');
    expect(rules('a.hbc', bytes('x' + 'gh' + 'p_' + 'a'.repeat(36) + 'y'))).toContain('secret');
  });
  it('never repeats the secret it found', () => {
    const s = 'AK' + 'IA' + '1234567890ABCDEF';
    expect(JSON.stringify(scanBundle('a.hbc', bytes(s)))).not.toContain(s);
  });
});

describe('scanCanary and overBudget', () => {
  it('the canary value in the output is a leak, its absence is not', () => {
    expect(scanCanary('a.hbc', bytes('..canary-123..'), 'canary-123')).toHaveLength(1);
    expect(scanCanary('a.hbc', bytes('..nothing..'), 'canary-123')).toEqual([]);
  });
  it('within budget is clean; over budget, a missing budget and a missing bundle are findings', () => {
    expect(overBudget({ hbc: 10, json: 1 }, { hbc: 10, json: 1 })).toEqual([]);
    expect(overBudget({ hbc: 11, json: 1 }, { hbc: 10, json: 1 }).map((x) => x.detail)).toEqual(['.hbc is 11 bytes gzip, over its budget of 10']);
    expect(overBudget({ hbc: 1, png: 5 }, { hbc: 10 })[0]?.detail).toContain('has no budget');
    expect(overBudget({ json: 1 }, { json: 1 })[0]?.detail).toContain('no .hbc bundle');
    expect(overBudget({ hbc: 1 }, { hbc: 0 })).toHaveLength(1);
  });
});
