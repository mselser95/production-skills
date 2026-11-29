// provenance: candidate; ttl: 2027-06-30; subject: Callout is an inline message that carries no live-region role by default, status or alert only when the caller asks, with an optional title and one class per tone
import { contractShape } from '@ds-scope/theme';
import { render, screen } from '@testing-library/react';
import { createRef } from 'react';
import { describe, expect, it, vi } from 'vitest';
import { CALLOUT_ROLES, CALLOUT_TONES, Callout } from './Callout.tsx';

describe('Callout role', () => {
  it('has no role and is not a live region by default: static content is not announced as a change', () => {
    const { container } = render(<Callout>Saved earlier</Callout>);
    const root = container.firstElementChild;
    expect(root?.tagName).toBe('DIV');
    expect(root?.hasAttribute('role')).toBe(false);
    expect(root?.hasAttribute('aria-live')).toBe(false);
    expect(screen.queryByRole('status')).toBeNull();
    expect(screen.queryByRole('alert')).toBeNull();
  });

  it('role="status" is a polite live region, role="alert" an assertive one, and "none" writes nothing', () => {
    render(
      <>
        <Callout role="status">Saved</Callout>
        <Callout role="alert">Failed</Callout>
        <Callout role="none">Static</Callout>
      </>,
    );
    expect(screen.getByRole('status').textContent).toBe('Saved');
    expect(screen.getByRole('alert').textContent).toBe('Failed');
    expect(screen.getByText('Static').closest('.ds-callout')?.hasAttribute('role')).toBe(false);
  });

  it('the role is independent of the tone (a danger callout is not an alert unless asked)', () => {
    render(<Callout tone="danger">Static danger</Callout>);
    expect(screen.queryByRole('alert')).toBeNull();
    expect(CALLOUT_ROLES).toEqual(['none', 'status', 'alert']);
  });
});

describe('Callout content', () => {
  it('shows an optional title before the message; the title is not a heading', () => {
    render(
      <Callout title="Heads up" tone="warning">
        Your plan ends soon.
      </Callout>,
    );
    const title = screen.getByText('Heads up');
    expect(title.className).toBe('ds-callout__title');
    expect(screen.queryByRole('heading')).toBeNull();
    const root = title.closest('.ds-callout');
    expect(root?.textContent).toBe('Heads upYour plan ends soon.');
  });

  it('renders no title element when there is no title', () => {
    const { container } = render(<Callout>Message</Callout>);
    expect(container.querySelector('.ds-callout__title')).toBeNull();
  });

  it('the words carry the tone: the text is all assistive technology reads, no tone attribute is written', () => {
    render(
      <Callout tone="danger" role="alert" title="Error">
        Payment failed.
      </Callout>,
    );
    const alert = screen.getByRole('alert');
    expect(alert.textContent).toBe('ErrorPayment failed.');
    expect(alert.getAttributeNames().sort()).toEqual(['class', 'role']);
  });
});

describe('Callout tones and class contract', () => {
  it('has one tone per color.feedback group (info, positive as success, caution as warning, negative as danger)', () => {
    expect(CALLOUT_TONES).toHaveLength(Object.keys(contractShape.color.feedback).length);
  });

  it('is ds-callout, ds-callout--<tone>, then a caller class; the default tone is info', () => {
    const table: string[] = [];
    for (const tone of CALLOUT_TONES) {
      const { unmount } = render(<Callout tone={tone}>x</Callout>);
      table.push(screen.getByText('x').closest('.ds-callout')?.className ?? '');
      unmount();
    }
    expect(table).toEqual(['ds-callout ds-callout--info', 'ds-callout ds-callout--success', 'ds-callout ds-callout--warning', 'ds-callout ds-callout--danger']);
    render(<Callout className="extra">Plain</Callout>);
    expect(screen.getByText('Plain').closest('.ds-callout')?.className).toBe('ds-callout ds-callout--info extra');
  });
});

describe('Callout root element, ref and attributes', () => {
  it('forwards ref to the root div (object and callback) and passes native attributes to it', () => {
    const objectRef = createRef<HTMLDivElement>();
    const callback = vi.fn();
    render(
      <>
        <Callout ref={objectRef} id="c1" data-probe="yes" role="status">
          One
        </Callout>
        <Callout ref={callback}>Two</Callout>
      </>,
    );
    const root = screen.getByRole('status');
    expect(objectRef.current).toBe(root);
    expect(root.getAttribute('id')).toBe('c1');
    expect(root.getAttribute('data-probe')).toBe('yes');
    expect(callback).toHaveBeenCalledWith(screen.getByText('Two').closest('.ds-callout'));
  });

  it('a native title attribute is not forwarded: title is the visible first line', () => {
    const { container } = render(<Callout title="Visible">x</Callout>);
    expect(container.firstElementChild?.hasAttribute('title')).toBe(false);
  });

  it('writes no inline style, whatever the tone', () => {
    for (const tone of CALLOUT_TONES) {
      const { unmount } = render(
        <Callout tone={tone} title="T">
          x
        </Callout>,
      );
      expect(document.querySelectorAll('[style]')).toHaveLength(0);
      unmount();
    }
  });
});

describe('Callout owned attributes at run time (values the types refuse, passed through a loose object)', () => {
  it('a role outside none, status and alert writes no role', () => {
    for (const role of ['banner', 'dialog', 'ALERT', 'log', '']) {
      const loose: Record<string, string> = { role };
      const { container, unmount } = render(<Callout {...loose}>Hello</Callout>);
      expect(container.firstElementChild?.hasAttribute('role'), `role="${role}"`).toBe(false);
      unmount();
    }
  });

  it('the live-region attributes are not forwarded: aria-live, aria-atomic and aria-relevant never reach the element, with or without a role', () => {
    const loose: Record<string, string> = { 'aria-live': 'assertive', 'aria-atomic': 'true', 'aria-relevant': 'all' };
    render(
      <>
        <Callout {...loose}>Static</Callout>
        <Callout role="status" {...loose}>Polite</Callout>
        <Callout role="alert" {...loose}>Assertive</Callout>
      </>,
    );
    for (const text of ['Static', 'Polite', 'Assertive']) {
      const root = screen.getByText(text).closest('.ds-callout');
      for (const attribute of ['aria-live', 'aria-atomic', 'aria-relevant']) expect(root?.hasAttribute(attribute), `${text}: ${attribute}`).toBe(false);
    }
    expect(screen.getByRole('status').textContent).toBe('Polite');
    expect(screen.getByRole('alert').textContent).toBe('Assertive');
  });

  it('a role passed in the loose object is the typed prop, not rest: only the allow-list reaches the element', () => {
    const loose: Record<string, string> = { role: 'status' };
    render(<Callout {...loose}>Hello</Callout>);
    expect(screen.getByRole('status').textContent).toBe('Hello');
    expect(CALLOUT_ROLES).toEqual(['none', 'status', 'alert']);
  });
});
