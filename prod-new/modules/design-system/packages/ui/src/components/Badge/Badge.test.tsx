// provenance: candidate; ttl: 2027-06-30; subject: Badge is a non-interactive span whose text is the content: no role, not focusable, not a live region, one class per tone from the theme contract
import { contractShape } from '@ds-scope/theme';
import { render, screen } from '@testing-library/react';
import { userEvent } from '@testing-library/user-event';
import { createRef } from 'react';
import { describe, expect, it, vi } from 'vitest';
import { BADGE_TONES, Badge } from './Badge.tsx';

describe('Badge element', () => {
  it('renders a <span> holding its text; the component writes no role (a span\'s implicit role is generic)', () => {
    const { container } = render(<Badge>Paid</Badge>);
    const badge = screen.getByText('Paid');
    expect(badge.tagName).toBe('SPAN');
    expect(container.firstElementChild).toBe(badge);
    expect(badge.hasAttribute('role')).toBe(false);
  });

  it('is not a live region: no status or alert role, no aria-live', () => {
    render(<Badge>Paid</Badge>);
    expect(screen.queryByRole('status')).toBeNull();
    expect(screen.queryByRole('alert')).toBeNull();
    expect(screen.getByText('Paid').hasAttribute('aria-live')).toBe(false);
  });

  it('is not focusable: no tabindex, and Tab passes over it', async () => {
    const user = userEvent.setup();
    render(<Badge>Paid</Badge>);
    const badge = screen.getByText('Paid');
    expect(badge.hasAttribute('tabindex')).toBe(false);
    await user.tab();
    expect(document.activeElement).not.toBe(badge);
  });

  it('owns role, tabindex and aria-live: a value passed through a cast is dropped', () => {
    const stray: Record<string, string> = { role: 'status', tabIndex: '0', 'aria-live': 'assertive' };
    render(<Badge {...stray}>Paid</Badge>);
    const badge = screen.getByText('Paid');
    expect(badge.hasAttribute('role')).toBe(false);
    expect(badge.hasAttribute('tabindex')).toBe(false);
    expect(badge.hasAttribute('aria-live')).toBe(false);
  });

  it('a click does nothing: it is not interactive', async () => {
    const user = userEvent.setup();
    render(<Badge>Paid</Badge>);
    const badge = screen.getByText('Paid');
    await user.click(badge);
    expect(badge.className).toBe('ds-badge ds-badge--neutral');
  });

  it('forwards ref and passes unknown and native attributes to the span', () => {
    const objectRef = createRef<HTMLSpanElement>();
    const callback = vi.fn();
    render(
      <>
        <Badge ref={objectRef} id="b1" title="Hint" data-probe="yes">
          One
        </Badge>
        <Badge ref={callback}>Two</Badge>
      </>,
    );
    const one = screen.getByText('One');
    expect(objectRef.current).toBe(one);
    expect(callback).toHaveBeenCalledWith(screen.getByText('Two'));
    expect(one.getAttribute('id')).toBe('b1');
    expect(one.getAttribute('title')).toBe('Hint');
    expect(one.getAttribute('data-probe')).toBe('yes');
  });

  it('writes no inline style, whatever the tone', () => {
    for (const tone of BADGE_TONES) {
      const { unmount } = render(<Badge tone={tone}>x</Badge>);
      expect(document.querySelectorAll('[style]')).toHaveLength(0);
      unmount();
    }
  });
});

describe('Badge tones come from the theme contract', () => {
  it('has neutral plus a tone for every color.feedback group (info, positive as success, caution as warning, negative as danger)', () => {
    expect(BADGE_TONES.filter((t) => t !== 'neutral')).toHaveLength(Object.keys(contractShape.color.feedback).length);
  });

  it('is ds-badge, ds-badge--<tone>, then a caller class; the default tone is neutral', () => {
    const table: string[] = [];
    for (const tone of BADGE_TONES) {
      const { unmount } = render(<Badge tone={tone}>x</Badge>);
      table.push(screen.getByText('x').className);
      unmount();
    }
    expect(table).toEqual(['ds-badge ds-badge--neutral', 'ds-badge ds-badge--info', 'ds-badge ds-badge--success', 'ds-badge ds-badge--warning', 'ds-badge ds-badge--danger']);
    render(<Badge className="extra">Plain</Badge>);
    expect(screen.getByText('Plain').className).toBe('ds-badge ds-badge--neutral extra');
  });

  it('the tone is not the meaning: the same tone with different words reads differently, and the text is all assistive technology gets', () => {
    render(
      <>
        <Badge tone="danger">Overdue</Badge>
        <Badge tone="danger">Failed</Badge>
      </>,
    );
    expect(screen.getByText('Overdue').textContent).toBe('Overdue');
    expect(screen.getByText('Failed').textContent).toBe('Failed');
    for (const badge of [screen.getByText('Overdue'), screen.getByText('Failed')]) {
      expect(badge.getAttributeNames().sort()).toEqual(['class']);
    }
  });
});
