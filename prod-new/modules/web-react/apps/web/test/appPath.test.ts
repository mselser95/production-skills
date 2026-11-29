// provenance: candidate; ttl: 2027-06-30; subject: appPath builds an in-app path whose parameters stay ONE path segment each, and refuses a value or template that would not
// @vitest-environment node
import { describe, expect, it } from 'vitest';
import { appPath } from '../src/appPath.ts';

const segments = (path: string): string[] => new URL(path, 'http://app.test').pathname.split('/').slice(1);

describe('appPath', () => {
  it('fills a placeholder with the value, and takes no parameter for a fixed path', () => {
    expect(appPath('/accounts/{id}', { id: 'acct_42' })).toBe('/accounts/acct_42');
    expect(appPath('/accounts/{id}/orders/{order}', { id: 'a', order: 'b-1' })).toBe('/accounts/a/orders/b-1');
    expect(appPath('/accounts')).toBe('/accounts');
  });

  it.each([
    ['a slash', 'a/b', 'a%2Fb'],
    ['a question mark', 'a?x=1', 'a%3Fx%3D1'],
    ['a hash', 'a#top', 'a%23top'],
    ['a percent sign (so %2e%2e cannot become a dot segment)', '%2e%2e', '%252e%252e'],
    ['a space', 'a b', 'a%20b'],
    ['a non-ASCII letter', 'café', 'caf%C3%A9'],
    ['an emoji', '\u{1F600}', '%F0%9F%98%80'],
    ['a backslash', 'a\\b', 'a%5Cb'],
    ['a dotted name that is not a dot segment', '...', '...'],
  ])('keeps %s inside its one segment', (_name, value, encoded) => {
    const path = appPath('/accounts/{id}/detail', { id: value });
    expect(path).toBe(`/accounts/${encoded}/detail`);
    const parts = segments(path);
    expect(parts).toHaveLength(3);
    expect(decodeURIComponent(parts[1] ?? '')).toBe(value);
    expect(new URL(path, 'http://app.test').search).toBe('');
    expect(new URL(path, 'http://app.test').hash).toBe('');
  });

  it.each([
    ['an empty value', ''],
    ['a single dot', '.'],
    ['a double dot', '..'],
    ['a lone surrogate (it cannot be encoded)', '\ud800'],
  ])('refuses %s as a parameter value', (_name, value) => {
    expect(() => appPath('/a/{id}', { id: value })).toThrow();
  });

  it('a placeholder named like an inherited member finds no parameter, and a value named like one is an ordinary value', () => {
    expect(() => appPath('/a/{toString}', {})).toThrow(/missing/);
    expect(appPath('/a/{id}', { id: 'constructor' })).toBe('/a/constructor');
  });

  it('refuses a placeholder without a parameter and a parameter without a placeholder', () => {
    expect(() => appPath('/a/{id}')).toThrow(/missing/);
    expect(() => appPath('/a/{id}', { other: 'x' })).toThrow(/no placeholder/);
  });

  it.each([['no leading slash', 'a/b'], ['a protocol-relative start', '//evil.test/x'], ['a scheme', 'https://evil.test/x'], ['a query', '/a?x=1'], ['a hash', '/a#x'], ['a dot segment', '/a/../b'], ['a backslash', '/a\\b'], ['a space', '/a b'], ['an empty template', '']])('refuses a template with %s', (_name, template) => {
    expect(() => appPath(template)).toThrow(/template/);
  });
});
