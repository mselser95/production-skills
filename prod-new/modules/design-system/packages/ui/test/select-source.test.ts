// provenance: candidate; ttl: 2027-06-30; subject: the Select source writes no role, key handler, tabindex or click handler of its own and builds a native select with the placeholder option as a direct child; pinning: true
// @vitest-environment node
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';

const source = readFileSync(join(dirname(fileURLToPath(import.meta.url)), '..', 'src', 'components', 'Select', 'Select.tsx'), 'utf8');
const code = source.replace(/\/\*[\s\S]*?\*\//g, '').replace(/^\s*\/\/.*$/gm, '');

describe('Select source', () => {
  it('writes no role other than the error alert, no key, click or pointer handler and no tabindex: the native control keeps its own keyboard model', () => {
    expect(code.match(/\brole=(?:\{[^}]*\}|"[^"]*")/g)).toEqual(['role={undefined}', 'role="alert"']);
    expect(code.match(/\bon(Key|Click|Mouse|Pointer|Touch)[A-Za-z]*\b/g)).toBeNull();
    expect(code).not.toMatch(/tabIndex|aria-activedescendant|aria-expanded|aria-haspopup|aria-controls/);
  });

  it('renders a native select and, for the placeholder, an option with an empty value that is disabled', () => {
    expect(code).toMatch(/<select\b/);
    expect(code).toMatch(/<option value="" disabled>/);
    expect(code).not.toMatch(/<(ul|li|input|datalist)\b/);
  });
});
