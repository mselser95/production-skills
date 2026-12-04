// provenance: candidate; ttl: 2027-06-30; subject: Progress is a native progress element (implicit role progressbar) with a clamped value, an indeterminate mode with no value, a required accessible name, and an animation turned off under reduced motion
import { render, screen } from '@testing-library/react';
import { StrictMode, createRef } from 'react';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { expectAccessibleName } from '../../../test/support/a11y.ts';
import { PROGRESS_DEFAULT_MAX, Progress } from './Progress.tsx';

describe('Progress role, name and value', () => {
  it('is a native <progress> with the progressbar role, named by aria-label', () => {
    render(<Progress aria-label="Upload" value={30} />);
    const bar = screen.getByRole('progressbar', { name: 'Upload' });
    expect(bar.tagName).toBe('PROGRESS');
    expectAccessibleName(bar, 'Upload');
  });

  it('is named by aria-labelledby', () => {
    render(
      <>
        <span id="lbl">Upload of photos</span>
        <Progress aria-labelledby="lbl" value={1} />
      </>,
    );
    expectAccessibleName(screen.getByRole('progressbar'), 'Upload of photos');
  });

  it('determinate: value and max are the native attributes; the default max is 100; no redundant aria-valuenow is written', () => {
    render(<Progress aria-label="Upload" value={30} />);
    const bar = screen.getByRole('progressbar');
    expect(bar.getAttribute('value')).toBe('30');
    expect(bar.getAttribute('max')).toBe(String(PROGRESS_DEFAULT_MAX));
    expect(bar.hasAttribute('aria-valuenow')).toBe(false);
    expect(bar.className).toBe('ds-progress ds-progress--determinate');
  });

  it('takes a custom max, and aria-valuetext', () => {
    render(<Progress aria-label="Files" value={3} max={10} aria-valuetext="3 of 10 files" />);
    const bar = screen.getByRole('progressbar');
    expect(bar.getAttribute('max')).toBe('10');
    expect(bar.getAttribute('value')).toBe('3');
    expect(bar.getAttribute('aria-valuetext')).toBe('3 of 10 files');
  });

  it('indeterminate: no value attribute and no aria-valuetext, whatever the caller passes', () => {
    for (const value of [undefined, null, Number.NaN, Number.POSITIVE_INFINITY]) {
      const { unmount } = render(<Progress aria-label="Loading" value={value} aria-valuetext="half" />);
      const bar = screen.getByRole('progressbar');
      expect(bar.hasAttribute('value')).toBe(false);
      expect(bar.hasAttribute('aria-valuetext')).toBe(false);
      expect(bar.className).toBe('ds-progress ds-progress--indeterminate');
      unmount();
    }
  });

  it('clamps the value into 0..max and never writes NaN', () => {
    const table: (string | null)[] = [];
    for (const value of [-5, 0, 50, 100, 250]) {
      const { unmount } = render(<Progress aria-label="x" value={value} />);
      table.push(screen.getByRole('progressbar').getAttribute('value'));
      unmount();
    }
    expect(table).toEqual(['0', '0', '50', '100', '100']);
    render(<Progress aria-label="y" value={20} max={10} />);
    expect(screen.getAllByRole('progressbar').at(-1)?.getAttribute('value')).toBe('10');
  });

  it('a max that is not a finite number above zero is the default', () => {
    for (const max of [Number.NaN, 0, -3, Number.POSITIVE_INFINITY]) {
      const { unmount } = render(<Progress aria-label="x" value={40} max={max} />);
      const bar = screen.getByRole('progressbar');
      expect(bar.getAttribute('max')).toBe('100');
      expect(bar.getAttribute('value')).toBe('40');
      unmount();
    }
  });

  it('owns role and the aria-value* attributes: values passed through a cast are dropped', () => {
    const stray: Record<string, string> = { role: 'meter', 'aria-valuenow': '99', 'aria-valuemin': '5', 'aria-valuemax': '7' };
    render(<Progress aria-label="x" value={10} {...stray} />);
    const bar = screen.getByRole('progressbar');
    for (const name of ['role', 'aria-valuenow', 'aria-valuemin', 'aria-valuemax']) expect(bar.hasAttribute(name)).toBe(false);
  });

  it('is not focusable and writes no inline style', () => {
    render(<Progress aria-label="x" value={10} />);
    const bar = screen.getByRole('progressbar');
    expect(bar.hasAttribute('tabindex')).toBe(false);
    expect(document.querySelectorAll('[style]')).toHaveLength(0);
  });

  it('forwards ref and passes native attributes and a caller class', () => {
    const ref = createRef<HTMLProgressElement>();
    render(<Progress ref={ref} aria-label="x" id="p1" data-probe="yes" className="extra" value={1} />);
    const bar = screen.getByRole('progressbar');
    expect(ref.current).toBe(bar);
    expect(bar.getAttribute('id')).toBe('p1');
    expect(bar.getAttribute('data-probe')).toBe('yes');
    expect(bar.className).toBe('ds-progress ds-progress--determinate extra');
  });
});

describe('Progress with a blank name', () => {
  afterEach(() => {
    vi.restoreAllMocks();
  });
  const blank: string = ' ';

  it('renders, and reports once in development, also under StrictMode', () => {
    const error = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    render(
      <StrictMode>
        <Progress aria-label={blank} value={1} />
      </StrictMode>,
    );
    expect(screen.getAllByRole('progressbar')).toHaveLength(1);
    expect(error).toHaveBeenCalledTimes(1);
    expect(String(error.mock.calls[0]?.[0])).toContain('Progress');
  });
});

describe('Progress with an invalid max', () => {
  afterEach(() => {
    vi.restoreAllMocks();
  });

  it('falls back to 100 and reports once per instance naming the component; a valid or absent max is silent', () => {
    const error = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    const { rerender } = render(<Progress aria-label="x" value={1} max={Number.NaN} />);
    expect(error).toHaveBeenCalledTimes(1);
    expect(String(error.mock.calls[0]?.[0])).toContain('Progress');
    rerender(<Progress aria-label="x" value={2} max={Number.NaN} />);
    expect(error).toHaveBeenCalledTimes(1);
    error.mockClear();
    render(<Progress aria-label="y" value={1} max={10} />);
    render(<Progress aria-label="z" value={1} />);
    expect(error).not.toHaveBeenCalled();
  });
});

describe('Progress stylesheet', () => {
  const css = readFileSync(join(process.cwd(), 'src/components/Progress/Progress.css'), 'utf8');
  it('animates only the indeterminate bar, and turns it off under prefers-reduced-motion', () => {
    expect(css).toMatch(/\.ds-progress--indeterminate\s*\{[^}]*animation:/);
    expect(css).toMatch(/@media \(prefers-reduced-motion: reduce\)\s*\{\s*\.ds-progress--indeterminate\s*\{[^}]*animation: none/);
  });

  it('forced colours: the fill and the indeterminate bar are CanvasText with forced-color-adjust: none, and the track keeps a CanvasText border (the token fill was 1.23:1 in Firefox dark forced colours, and Highlight 2.94:1 in its forced palette)', () => {
    const block = /@media \(forced-colors: active\)\s*\{([\s\S]*?)\n\}/.exec(css)?.[1] ?? '';
    for (const sel of ['.ds-progress::-webkit-progress-value', '.ds-progress::-moz-progress-bar', '.ds-progress--indeterminate']) {
      const rule = new RegExp(`${sel.replaceAll('.', '\\.')}\\s*\\{([^}]*)\\}`).exec(block)?.[1] ?? '';
      expect(rule, sel).toMatch(/background-color: CanvasText/);
      expect(rule, sel).toMatch(/forced-color-adjust: none/);
    }
    expect(block).toMatch(/\.ds-progress\s*\{[^}]*border-color: CanvasText/);
    expect(/\.ds-progress\s*\{[^}]*forced-color-adjust/.exec(block), 'the determinate host must stay forced').toBeNull();
    expect(block).toMatch(/\.ds-progress--indeterminate\s*\{[^}]*animation: none[^}]*opacity: 1/);
  });

  it('indeterminate opacity never drops below 0.8 (3.85:1 or more against the track in both themes), and is 1 under prefers-reduced-motion', () => {
    const frames = /@keyframes ds-progress-pulse\s*\{([\s\S]*?)\n\}/.exec(css)?.[1] ?? '';
    const levels = [...(/@keyframes ds-progress-pulse[\s\S]*?\n\}/.exec(css)?.[0] ?? '').matchAll(/opacity:\s*([\d.]+)/g)].map((m) => Number(m[1]));
    expect(frames).not.toBe('');
    expect(levels.length).toBeGreaterThan(0);
    expect(Math.min(...levels)).toBeGreaterThanOrEqual(0.8);
    expect(css).toMatch(/@media \(prefers-reduced-motion: reduce\)\s*\{\s*\.ds-progress--indeterminate\s*\{[^}]*opacity: 1;/);
  });
});
