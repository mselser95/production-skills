// provenance: candidate; ttl: 2027-06-30; subject: the configuration is validated at start-up, a missing or insecure API address is a problem and never a default, and a release build refuses plain http even for a local address
import { readConfig } from '../src/shared/config.ts';

const dev = { allowLocalHttp: true };
const release = { allowLocalHttp: false };
const env = (v: unknown) => ({ EXPO_PUBLIC_API_BASE_URL: v });

describe('readConfig', () => {
  it('accepts an https address', () => {
    expect(readConfig(env('https://api.example.test/v1'), release)).toEqual({ ok: true, value: { apiBaseUrl: 'https://api.example.test/v1' } });
  });
  it.each([undefined, '', '   ', 42, null])('%p is missing, never a default', (v) => {
    expect(readConfig(env(v), dev)).toEqual({ ok: false, problem: 'api-base-url-missing' });
  });
  it.each(['not a url', '//x', 'ftp://x.test', 'https://user:pw@x.test/', 'https://x.test/?token=1'])('%p is invalid', (v) => {
    const r = readConfig(env(v), dev);
    expect(r.ok).toBe(false);
  });
  it('plain http to localhost is accepted in a development build only', () => {
    expect(readConfig(env('http://localhost:8080/v1'), dev).ok).toBe(true);
    expect(readConfig(env('http://127.0.0.1:8080/v1'), dev).ok).toBe(true);
    expect(readConfig(env('http://localhost:8080/v1'), release)).toEqual({ ok: false, problem: 'api-base-url-insecure' });
  });
  it('plain http to any other host is refused, in both', () => {
    expect(readConfig(env('http://api.example.test/v1'), dev)).toEqual({ ok: false, problem: 'api-base-url-insecure' });
    expect(readConfig(env('http://localhost.evil.test/v1'), dev)).toEqual({ ok: false, problem: 'api-base-url-insecure' });
  });
  it('the problem never echoes the value', () => {
    expect(JSON.stringify(readConfig(env('http://secret-host.test/'), dev))).not.toContain('secret-host');
  });
});
