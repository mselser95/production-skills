// provenance: candidate; ttl: 2027-06-30; subject: safeTarget accepts an in-app path, a mailto address and an https URL of an allow-listed origin, and refuses every other scheme, protocol-relative and backslash form, whitespace and control characters, and every percent-encoded spelling of those
import { describe, expect, it } from 'vitest';
import { safeTarget } from '../src/safeTarget.ts';

const ORIGINS = { origins: ['https://docs.example.test', 'https://shop.example.test:8443'] } as const;
const chr = (n: number): string => String.fromCharCode(n);

describe('accepted', () => {
  it('an in-app path, with a query, a fragment and an encoded space', () => {
    for (const ok of ['/', '/accounts/4821', '/a/b?x=1&y=2#top', '/accounts/a%20b', '/%E2%82%AC']) expect(safeTarget(ok)).toBe(ok);
  });
  it('mailto, whatever the case of the scheme (the scheme is returned in lower case)', () => {
    expect(safeTarget('mailto:help@example.test')).toBe('mailto:help@example.test');
    expect(safeTarget('MAILTO:help@example.test')).toBe('mailto:help@example.test');
  });
  it('an https URL only when its origin is on the allow-list', () => {
    expect(safeTarget('https://docs.example.test/guide?a=1', ORIGINS)).toBe('https://docs.example.test/guide?a=1');
    expect(safeTarget('HTTPS://DOCS.EXAMPLE.TEST/x', ORIGINS)).toBe('https://docs.example.test/x');
    expect(safeTarget('https://shop.example.test:8443/', ORIGINS)).toBe('https://shop.example.test:8443/');
    expect(safeTarget('https://docs.example.test/guide')).toBeNull();
    expect(safeTarget('https://other.example.test/', ORIGINS)).toBeNull();
    expect(safeTarget('https://shop.example.test/', ORIGINS)).toBeNull();
  });
});

describe('refused schemes', () => {
  it('javascript, data, vbscript, blob, file, http and anything unknown, in any case', () => {
    for (const bad of ['javascript:alert(1)', 'JaVaScRiPt:alert(1)', 'data:text/html,<b>x</b>', 'DATA:text/html;base64,AAAA', 'vbscript:x', 'blob:https://docs.example.test/uuid', 'file:///etc/passwd', 'http://docs.example.test/', 'ftp://x/', 'ws://x/', 'tel:+1', 'foo:bar']) {
      expect(safeTarget(bad, ORIGINS), bad).toBeNull();
    }
  });
  it('a scheme hidden by a tab, a newline or a carriage return inside it (browsers drop them)', () => {
    for (const bad of ['java\tscript:alert(1)', 'java\nscript:alert(1)', 'java\rscript:alert(1)', 'jav&#x09;ascript:alert(1)'.replace('&#x09;', '\t')]) expect(safeTarget(bad), JSON.stringify(bad)).toBeNull();
  });
});

describe('canonical form and mailto parameters', () => {
  it('an in-app path is returned in its canonical form (dot segments resolved), never as typed', () => {
    expect(safeTarget('/a/./b')).toBe('/a/b');
    expect(safeTarget('/a/b/../c?x=1#f')).toBe('/a/c?x=1#f');
    expect(safeTarget('/a/%2e%2e/c')).toBe('/c');
  });
  it('a path that resolves to a protocol-relative form is refused after canonicalisation', () => {
    for (const bad of ['/..//evil.test', '/.//evil.test', '/a/..//evil.test', '/%2e%2e//evil.test', '/./%2e//evil.test']) expect(safeTarget(bad), bad).toBeNull();
  });
  it('mailto allows subject and body, and refuses every other parameter (no cc, bcc, to or header injection)', () => {
    expect(safeTarget('mailto:a@example.test?subject=Hi&body=Text')).toBe('mailto:a@example.test?subject=Hi&body=Text');
    expect(safeTarget('mailto:a@example.test?SUBJECT=Hi')).toBe('mailto:a@example.test?subject=Hi');
    for (const bad of ['mailto:a@example.test?cc=b@example.test', 'mailto:a@example.test?subject=x&bcc=b@example.test', 'mailto:?to=b@example.test', 'mailto:a@example.test?%62cc=b@example.test', 'mailto:a@example.test?', 'mailto:?subject=x']) {
      expect(safeTarget(bad), bad).toBeNull();
    }
  });
});

describe('mailto: one address, safe parameters, canonical output', () => {
  it('extra recipients and smuggled parameters in the address part are refused, raw or encoded', () => {
    for (const bad of ['mailto:a@x.com,evil@y.com', 'mailto:a@x.com;evil@y.com', 'mailto:a@x.com%2Cevil@y.com', 'mailto:a@x.com%2cevil@y.com', 'mailto:a@x.com%3Bevil@y.com', 'mailto:a@x.com%3Fcc=evil@y.com',
      'mailto:a@x.com%3fbcc=evil@y.com', 'mailto:a@x.com%0D%0ABcc:evil@y.com', 'mailto:a@x.com%0Abcc:evil@y.com', 'mailto:a@x.com#frag', 'mailto:a@x.com&cc=b@y.com', 'mailto:<a@x.com>', 'mailto:"a"@x.com', 'mailto:a@x.com%25',
      'mailto:a', 'mailto:@x.com', 'mailto:a@', 'mailto:a@@x.com', 'mailto:a@b@x.com', 'mailto:%61@x.com%2Cevil@y.com', 'mailto:a@x.com%252Cevil@y.com', 'mailto:' + 'a'.repeat(300) + '@x.com']) {
      expect(safeTarget(bad), bad).toBeNull();
    }
  });
  it('a header break (raw or encoded, any case, once or twice) in a parameter value is refused', () => {
    for (const bad of ['mailto:a@x.com?subject=Hi%0D%0ABcc:evil@y.com', 'mailto:a@x.com?subject=Hi%0abcc:evil@y.com', 'mailto:a@x.com?body=x%0D%0Ay', 'mailto:a@x.com?subject=Hi%250D%250ABcc:evil@y.com', 'mailto:a@x.com?subject=a%00b', 'mailto:a@x.com?subject=a%E2%80%A8b']) {
      expect(safeTarget(bad), bad).toBeNull();
    }
  });
  it('a plain address, and subject and body with spaces and unicode, are accepted and rebuilt canonically', () => {
    expect(safeTarget('mailto:a.b+tag@example.test')).toBe('mailto:a.b+tag@example.test');
    expect(safeTarget('MAILTO:a@example.test')).toBe('mailto:a@example.test');
    expect(safeTarget('mailto:a@example.test?subject=Hello%20World&body=Caf%C3%A9%20%E2%82%AC')).toBe('mailto:a@example.test?subject=Hello%20World&body=Caf%C3%A9%20%E2%82%AC');
    expect(safeTarget('mailto:a@example.test?SUBJECT=x')).toBe('mailto:a@example.test?subject=x');
    expect(safeTarget('mailto:a@example.test?subject=a%26b%3Dc')).toBe('mailto:a@example.test?subject=a%26b%3Dc');
  });
});

describe('refused shapes', () => {
  it('protocol-relative and backslash forms', () => {
    for (const bad of ['//evil.test', '//evil.test/path', '///evil.test', '\\\\evil.test', '/\\evil.test', '\\/evil.test', '/a\\b', 'https:\\\\docs.example.test']) expect(safeTarget(bad, ORIGINS), bad).toBeNull();
  });
  it('leading and trailing whitespace, and control characters anywhere', () => {
    for (const bad of [' /a', '/a ', '\t/a', '\n/a', '/a\n', '/a\u0000b', '/a' + chr(0x7f), '/a' + chr(0x85), chr(0x2028) + '/a', '/a' + chr(0x2029), chr(0xfeff) + '/a', chr(0xa0) + '/a', ' javascript:alert(1)', '\u0001javascript:alert(1)']) {
      expect(safeTarget(bad), JSON.stringify(bad)).toBeNull();
    }
  });
  it('the empty string, a non-string, an over-long value and a bare relative reference', () => {
    for (const bad of ['', 'a/b', './a', '../a', '?q=1', '#frag', './/evil.test', 'evil.test']) expect(safeTarget(bad), bad).toBeNull();
    for (const bad of [null, undefined, 1, {}, ['/a'], true]) expect(safeTarget(bad)).toBeNull();
    expect(safeTarget('/' + 'a'.repeat(2048))).toBeNull();
  });
  it('credentials in an https URL, and a malformed one', () => {
    expect(safeTarget('https://user:pw@docs.example.test/', ORIGINS)).toBeNull();
    expect(safeTarget('https://user@docs.example.test/', ORIGINS)).toBeNull();
    expect(safeTarget('https://', ORIGINS)).toBeNull();
    expect(safeTarget('https:///x', ORIGINS)).toBeNull();
  });
  it('mailto with nothing after it', () => {
    expect(safeTarget('mailto:')).toBeNull();
  });
});

describe('percent-encoded spellings of the refused forms', () => {
  it('an encoded protocol-relative or backslash prefix, once or twice or three times', () => {
    for (const bad of ['/%2Fevil.test', '/%2fevil.test', '/%252Fevil.test', '/%25252Fevil.test', '/%5Cevil.test', '/%5cevil.test', '/%255Cevil.test', '/a%5Cb']) expect(safeTarget(bad), bad).toBeNull();
  });
  it('an encoded control character or line break', () => {
    for (const bad of ['/a%0Ab', '/a%0d%0aSet-Cookie:x', '/a%09b', '/a%00b', '/a%250Ab', '/a%7Fb', '/a%C2%85b', '/a%E2%80%A8b']) expect(safeTarget(bad), bad).toBeNull();
  });
  it('an encoded scheme (raw text does not start with one, decoded text does)', () => {
    for (const bad of ['%6Aavascript:alert(1)', '%6aavascript%3Aalert(1)', '/%6Aavascript:alert(1)'.slice(1), 'java%09script:alert(1)', '%256Aavascript:alert(1)']) expect(safeTarget(bad, ORIGINS), bad).toBeNull();
  });
  it('a malformed escape is plain text, not a way round the rules', () => {
    expect(safeTarget('/a%zz')).toBe('/a%zz');
    expect(safeTarget('/%E0%A4%A')).toBe('/%E0%A4%A');
    expect(safeTarget('//%E0%A4%A')).toBeNull();
  });
  it('an encoded host does not turn a path into an origin', () => {
    expect(safeTarget('/%68ttps://evil.test')).toBe('/%68ttps://evil.test'); // still a PATH on this origin: harmless
    expect(safeTarget('https%3A//evil.test', ORIGINS)).toBeNull();
  });
});
