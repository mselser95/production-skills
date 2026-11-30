// provenance: candidate; ttl: 2027-06-30; subject: the Link source writes no role, no key, click or pointer handler and no tabindex, renders an anchor, and writes target _blank only together with its words; pinning: true
// @vitest-environment node
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';

const source = readFileSync(join(dirname(fileURLToPath(import.meta.url)), '..', 'src', 'components', 'Link', 'Link.tsx'), 'utf8');
const code = source.replace(/\/\*[\s\S]*?\*\//g, '').replace(/^\s*\/\/.*$/gm, '');

describe('Link source', () => {
  it('writes no role but the dropped one, and no key, click or pointer handler and no tabindex: the anchor keeps its own keyboard model', () => {
    expect(code.match(/\brole=(?:\{[^}]*\}|"[^"]*")/g)).toEqual(['role={undefined}']);
    expect(code.match(/\bon(Key|Click|Mouse|Pointer|Touch)[A-Za-z]*\b/g)).toBeNull();
    expect(code).not.toMatch(/tabIndex|aria-disabled|preventDefault/);
  });

  it('renders a native anchor and nothing that navigates by script', () => {
    expect(code).toMatch(/<a\b/);
    expect(code).not.toMatch(/<(button|div role)\b|window\.|location\.|history\./);
  });

  it('writes the _blank target only when the words are there', () => {
    expect(code).toContain("target={opensNew ? '_blank' : keyword === '_blank' ? undefined : keyword}");
  });
});
