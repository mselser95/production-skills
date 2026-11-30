// provenance: candidate; ttl: 2027-06-30; subject: Button renders a native button, activates by keyboard and pointer, and blocks activation while disabled or loading
import { contractShape } from '@ds-scope/theme';
import { render, screen } from '@testing-library/react';
import { userEvent } from '@testing-library/user-event';
import { createRef } from 'react';
import { describe, expect, it, vi } from 'vitest';
import { expectAccessibleName } from '../../../test/support/a11y.ts';
import { BUTTON_SIZES, BUTTON_VARIANTS, Button } from './Button.tsx';

describe('Button element', () => {
  it('renders a real <button type="button"> and never a div', () => {
    const { container } = render(<Button>Save</Button>);
    const button = screen.getByRole('button', { name: 'Save' });
    expect(button.tagName).toBe('BUTTON');
    expect(button.getAttribute('type')).toBe('button');
    expect(container.querySelector('div[role="button"]')).toBeNull();
    expectAccessibleName(button, 'Save');
  });

  it('passes type="submit" and type="reset" through', () => {
    render(
      <>
        <Button type="submit">Send</Button>
        <Button type="reset">Clear</Button>
      </>,
    );
    expect(screen.getByRole('button', { name: 'Send' }).getAttribute('type')).toBe('submit');
    expect(screen.getByRole('button', { name: 'Clear' }).getAttribute('type')).toBe('reset');
  });

  it('forwards ref to the button element (object and callback refs)', () => {
    const objectRef = createRef<HTMLButtonElement>();
    const callback = vi.fn();
    render(
      <>
        <Button ref={objectRef}>One</Button>
        <Button ref={callback}>Two</Button>
      </>,
    );
    expect(objectRef.current).toBe(screen.getByRole('button', { name: 'One' }));
    expect(callback).toHaveBeenCalledWith(screen.getByRole('button', { name: 'Two' }));
  });

  it('passes unknown and native attributes to the DOM element', () => {
    render(
      <Button id="b1" name="field" value="v" title="Hint" aria-describedby="d1" data-probe="yes" form="f1">
        Go
      </Button>,
    );
    const button = screen.getByRole('button', { name: 'Go' });
    expect(button.getAttribute('id')).toBe('b1');
    expect(button.getAttribute('name')).toBe('field');
    expect(button.getAttribute('value')).toBe('v');
    expect(button.getAttribute('title')).toBe('Hint');
    expect(button.getAttribute('aria-describedby')).toBe('d1');
    expect(button.getAttribute('data-probe')).toBe('yes');
    expect(button.getAttribute('form')).toBe('f1');
  });

  it('writes no inline style, whatever the variant or size', () => {
    for (const variant of BUTTON_VARIANTS) {
      for (const size of BUTTON_SIZES) {
        const { unmount } = render(
          <Button variant={variant} size={size} loading leadingIcon="i">
            Label
          </Button>,
        );
        expect(screen.getByRole('button').hasAttribute('style')).toBe(false);
        expect(document.querySelectorAll('[style]')).toHaveLength(0);
        unmount();
      }
    }
  });
});

describe('Button variants and sizes come from the theme contract', () => {
  it('has one variant per color.action group and one size per controlHeight', () => {
    expect([...BUTTON_VARIANTS].sort()).toEqual(Object.keys(contractShape.color.action).sort());
    expect([...BUTTON_SIZES].sort()).toEqual(Object.keys(contractShape.controlHeight).sort());
  });
});

describe('Button class contract', () => {
  it('is ds-button, ds-button--<variant>, ds-button--<size>, in that order', () => {
    const table: string[] = [];
    for (const variant of BUTTON_VARIANTS) {
      for (const size of BUTTON_SIZES) {
        const { unmount } = render(
          <Button variant={variant} size={size}>
            x
          </Button>,
        );
        table.push(screen.getByRole('button').className);
        unmount();
      }
    }
    expect(table).toEqual([
      'ds-button ds-button--primary ds-button--sm',
      'ds-button ds-button--primary ds-button--md',
      'ds-button ds-button--primary ds-button--lg',
      'ds-button ds-button--primary ds-button--xl',
      'ds-button ds-button--secondary ds-button--sm',
      'ds-button ds-button--secondary ds-button--md',
      'ds-button ds-button--secondary ds-button--lg',
      'ds-button ds-button--secondary ds-button--xl',
      'ds-button ds-button--destructive ds-button--sm',
      'ds-button ds-button--destructive ds-button--md',
      'ds-button ds-button--destructive ds-button--lg',
      'ds-button ds-button--destructive ds-button--xl',
    ]);
  });

  it('defaults to primary and md, marks loading, and appends a caller class last', () => {
    render(
      <>
        <Button>Plain</Button>
        <Button loading className="extra">
          Busy
        </Button>
      </>,
    );
    expect(screen.getByRole('button', { name: 'Plain' }).className).toBe('ds-button ds-button--primary ds-button--md');
    expect(screen.getByRole('button', { name: 'Busy' }).className).toBe('ds-button ds-button--primary ds-button--md ds-button--loading extra');
  });
});

describe('Button activation', () => {
  it('click, Enter and Space each fire onClick exactly once', async () => {
    const user = userEvent.setup();
    const onClick = vi.fn();
    render(<Button onClick={onClick}>Go</Button>);
    const button = screen.getByRole('button', { name: 'Go' });
    await user.tab();
    expect(document.activeElement).toBe(button);
    await user.keyboard('{Enter}');
    expect(onClick).toHaveBeenCalledTimes(1);
    await user.keyboard(' ');
    expect(onClick).toHaveBeenCalledTimes(2);
    await user.click(button);
    expect(onClick).toHaveBeenCalledTimes(3);
  });

  it('a disabled button fires nothing, is not focusable and is natively disabled', async () => {
    const user = userEvent.setup();
    const onClick = vi.fn();
    render(
      <Button disabled onClick={onClick}>
        Go
      </Button>,
    );
    const button = screen.getByRole('button', { name: 'Go' });
    await user.click(button);
    await user.tab();
    await user.keyboard('{Enter}');
    await user.keyboard(' ');
    expect(onClick).not.toHaveBeenCalled();
    expect(button.hasAttribute('disabled')).toBe(true);
    expect(document.activeElement).not.toBe(button);
  });
});

describe('Button loading state', () => {
  it('announces aria-busy and aria-disabled, and is not natively disabled', () => {
    render(<Button loading>Save</Button>);
    const button = screen.getByRole('button', { name: 'Save' });
    expect(button.getAttribute('aria-busy')).toBe('true');
    expect(button.getAttribute('aria-disabled')).toBe('true');
    expect(button.hasAttribute('disabled')).toBe(false);
  });

  it('carries no aria-busy and no aria-disabled when idle', () => {
    render(<Button>Save</Button>);
    const button = screen.getByRole('button', { name: 'Save' });
    expect(button.hasAttribute('aria-busy')).toBe(false);
    expect(button.hasAttribute('aria-disabled')).toBe(false);
  });

  it('stays focusable and fires onClick for neither click, Enter nor Space', async () => {
    const user = userEvent.setup();
    const onClick = vi.fn();
    render(
      <Button loading onClick={onClick}>
        Save
      </Button>,
    );
    const button = screen.getByRole('button', { name: 'Save' });
    await user.tab();
    expect(document.activeElement).toBe(button);
    await user.click(button);
    await user.keyboard('{Enter}');
    await user.keyboard(' ');
    expect(onClick).not.toHaveBeenCalled();
  });

  it('does not submit its form while loading, and does when idle (control)', async () => {
    const user = userEvent.setup();
    const onSubmit = vi.fn((event: { preventDefault: () => void }) => {
      event.preventDefault();
    });
    const { rerender } = render(
      <form onSubmit={onSubmit}>
        <Button type="submit" loading>
          Send
        </Button>
      </form>,
    );
    await user.click(screen.getByRole('button', { name: 'Send' }));
    expect(onSubmit).not.toHaveBeenCalled();
    rerender(
      <form onSubmit={onSubmit}>
        <Button type="submit">Send</Button>
      </form>,
    );
    await user.click(screen.getByRole('button', { name: 'Send' }));
    expect(onSubmit).toHaveBeenCalledTimes(1);
  });

  it('keeps the accessible name while loading (the spinner is hidden from assistive technology)', () => {
    render(<Button loading>Save</Button>);
    expectAccessibleName(screen.getByRole('button'), 'Save');
  });
});

describe('Button accessible name and icons', () => {
  it('takes the name from the children', () => {
    render(<Button>Delete account</Button>);
    expectAccessibleName(screen.getByRole('button'), 'Delete account');
  });

  it('an icon-only button is named by aria-label', () => {
    render(<Button aria-label="Close" leadingIcon="x" />);
    expectAccessibleName(screen.getByRole('button'), 'Close');
  });

  it('icons are decorative: hidden from assistive technology, leading before the label and trailing after', () => {
    render(
      <Button leadingIcon={<i data-probe="lead">L</i>} trailingIcon={<i data-probe="trail">T</i>}>
        Next
      </Button>,
    );
    const button = screen.getByRole('button');
    expectAccessibleName(button, 'Next');
    const icons = button.querySelectorAll('.ds-button__icon');
    expect(icons).toHaveLength(2);
    for (const icon of icons) expect(icon.getAttribute('aria-hidden')).toBe('true');
    const order = [...button.children].map((c) => c.className);
    expect(order).toEqual(['ds-button__icon', 'ds-button__label', 'ds-button__icon']);
    expect(button.children[0]?.querySelector('[data-probe="lead"]')).not.toBeNull();
    expect(button.children[2]?.querySelector('[data-probe="trail"]')).not.toBeNull();
  });
});

describe('Button loading does not change its size: the spinner takes the place of an icon', () => {
  const classesOf = (button: HTMLElement): (string | null)[] => [...button.children].map((c) => c.getAttribute('class'));

  it('icon only: the spinner is drawn over the icon slot, which keeps the icon; idle has no spinner', () => {
    const { rerender } = render(<Button aria-label="Close" loading leadingIcon={<i data-testid="icon" />} />);
    const button = screen.getByRole('button', { name: 'Close' });
    expect(classesOf(button)).toEqual(['ds-button__icon ds-button__icon--busy']);
    expect(button.querySelectorAll('.ds-button__spinner')).toHaveLength(1);
    expect(button.querySelector('.ds-button__icon > .ds-button__spinner')).not.toBeNull();
    expect(button.querySelector('.ds-button__icon')?.contains(screen.getByTestId('icon'))).toBe(true);
    rerender(<Button aria-label="Close" leadingIcon={<i data-testid="icon" />} />);
    expect(classesOf(button)).toEqual(['ds-button__icon']);
    expect(button.querySelector('.ds-button__spinner')).toBeNull();
  });

  it('a leading icon with a label: the spinner replaces the leading icon (no spinner beside it); the trailing icon is untouched', () => {
    render(<Button loading leadingIcon="+" trailingIcon=">">Add</Button>);
    const button = screen.getByRole('button', { name: 'Add' });
    expect(classesOf(button)).toEqual(['ds-button__icon ds-button__icon--busy', 'ds-button__label', 'ds-button__icon']);
    expect(button.querySelectorAll('.ds-button__spinner')).toHaveLength(1);
    expect(button.children[0]?.querySelector('.ds-button__spinner')).not.toBeNull();
    expect(button.children[2]?.querySelector('.ds-button__spinner')).toBeNull();
  });

  it('no label and only a trailing icon: the spinner takes the trailing slot', () => {
    render(<Button aria-label="Next" loading trailingIcon={<i />} />);
    const button = screen.getByRole('button', { name: 'Next' });
    expect(classesOf(button)).toEqual(['ds-button__icon ds-button__icon--busy']);
    expect(button.querySelectorAll('.ds-button__spinner')).toHaveLength(1);
  });

  it('a label alone has no icon to take over: the spinner is beside the label, before it, and the slot classes are absent', () => {
    render(<Button loading>Save</Button>);
    const button = screen.getByRole('button', { name: 'Save' });
    expect(classesOf(button)).toEqual(['ds-button__spinner', 'ds-button__label']);
  });

  it.each([
    ['false', false],
    ['true', true],
    ['the empty string', ''],
    ['null', null],
    ['undefined', undefined],
  ])('children that React renders as nothing (%s) are no label: the spinner takes the trailing icon and no label is written', (_name, children) => {
    render(
      <Button aria-label="Next" loading trailingIcon={<i />}>
        {children}
      </Button>,
    );
    const button = screen.getByRole('button', { name: 'Next' });
    expect(classesOf(button)).toEqual(['ds-button__icon ds-button__icon--busy']);
    expect(button.querySelectorAll('.ds-button__spinner')).toHaveLength(1);
    expect(button.querySelector('.ds-button__label')).toBeNull();
  });

  it.each([
    ['false', false],
    ['true', true],
    ['the empty string', ''],
  ])('an icon that React renders as nothing (%s) is no icon: no slot is written and the spinner goes beside the label', (_name, icon) => {
    render(
      <Button loading leadingIcon={icon} trailingIcon={icon}>
        Save
      </Button>,
    );
    const button = screen.getByRole('button', { name: 'Save' });
    expect(classesOf(button)).toEqual(['ds-button__spinner', 'ds-button__label']);
  });

  it('the spinner is hidden from assistive technology wherever it is', () => {
    render(<Button loading leadingIcon="+">Add</Button>);
    expect(screen.getByRole('button', { name: 'Add' }).querySelector('.ds-button__spinner')?.closest('[aria-hidden="true"]')).not.toBeNull();
  });
});
