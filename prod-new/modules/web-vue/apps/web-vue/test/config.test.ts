// provenance: candidate; ttl: 2027-06-30; subject: the configuration is validated in one place and never falls back to a default URL
import { describe, expect, it } from 'vitest';
import { readConfig } from '../src/config.ts';

describe('readConfig', () => {
  it.each([
    ['an https URL', 'https://api.example.test/v1'],
    ['a local http URL', 'http://localhost:8080'],
    ['a loopback http URL', 'http://127.0.0.1:3000/v1'],
  ])('accepts %s', (_name, value) => {
    expect(readConfig({ VITE_API_BASE_URL: value })).toEqual({ ok: true, value: { apiBaseUrl: value } });
  });

  it.each([
    ['no variable at all', {}],
    ['undefined', { VITE_API_BASE_URL: undefined }],
    ['an empty string', { VITE_API_BASE_URL: '' }],
    ['only spaces', { VITE_API_BASE_URL: '   ' }],
    ['a number', { VITE_API_BASE_URL: 8080 }],
  ])('%s: the problem is "missing", never a default URL', (_name, env) => {
    expect(readConfig(env)).toEqual({ ok: false, problem: 'api-base-url-missing' });
  });

  it.each([
    ['text that is not a URL', 'not a url'],
    ['a relative path', '/v1'],
    ['another scheme', 'ftp://files.example.test'],
    ['credentials in the URL', 'https://user:pass@api.example.test'],
    ['a query string', 'https://api.example.test/v1?x=1'],
    ['a fragment', 'https://api.example.test/v1#top'],
  ])('refuses %s as invalid', (_name, value) => {
    expect(readConfig({ VITE_API_BASE_URL: value })).toEqual({ ok: false, problem: 'api-base-url-invalid' });
  });

  it.each([
    ['plain http to a public host', 'http://api.example.test'],
    ['a host that only starts with localhost', 'http://localhost.example.test'],
    ['a host that only starts with localhost, no dot', 'http://localhostile.test:80'],
  ])('refuses %s as insecure', (_name, value) => {
    expect(readConfig({ VITE_API_BASE_URL: value })).toEqual({ ok: false, problem: 'api-base-url-insecure' });
  });

  it('a problem never echoes the value it refused', () => {
    const value = 'https://user:hunter2@api.example.test';
    expect(JSON.stringify(readConfig({ VITE_API_BASE_URL: value }))).not.toContain('hunter2');
  });
});
