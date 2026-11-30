// provenance: candidate; ttl: 2027-06-30; subject: IconButton is a native button whose only content is a decorative icon, named by aria-label or aria-labelledby, and keeps Button's disabled and loading behaviour
import { render, screen } from '@testing-library/react';
import { userEvent } from '@testing-library/user-event';
import { StrictMode, createRef } from 'react';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { expectAccessibleName } from '../../../test/support/a11y.ts';
import { BUTTON_SIZES } from '../Button/Button.tsx';
import { IconButton } from './IconButton.tsx';

const icon = <svg data-testid="icon" focusable="false" />;

describe('IconButton element and name', () => {
  it('renders a real <button type="button"> named by aria-label', () => {
    render(<IconButton aria-label="Close">{icon}</IconButton>);
    const button = screen.getByRole('button', { name: 'Close' });
    expect(button.tagName).toBe('BUTTON');
    expect(button.getAttribute('type')).toBe('button');
    expectAccessibleName(button, 'Close');
  });

  it('is named by aria-labelledby', () => {
    render(
      <>
        <span id="lbl">Close dialog</span>
        <IconButton aria-labelledby="lbl">{icon}</IconButton>
      </>,
    );
    expectAccessibleName(screen.getByRole('button'), 'Close dialog');
  });

  it('the icon is decorative: hidden from assistive technology, and not part of the name', () => {
    render(
      <>
        <span id="lbl">Remove</span>
        <IconButton aria-labelledby="lbl">
          <span data-testid="glyph">x-glyph</span>
        </IconButton>
      </>,
    );
    const glyph = screen.getByTestId('glyph');
    expect(glyph.closest('[aria-hidden="true"]')).not.toBeNull();
    expect(screen.getAllByRole('button')).toHaveLength(1);
    expectAccessibleName(screen.getByRole('button'), 'Remove');
  });

  it('has no visible label of its own: the icon is its only child', () => {
    render(<IconButton aria-label="Close">{icon}</IconButton>);
    const button = screen.getByRole('button');
    expect(button.querySelector('.ds-button__label')).toBeNull();
    expect(button.querySelectorAll('.ds-button__icon')).toHaveLength(1);
    expect(button.querySelector('.ds-button__icon [data-testid="icon"]')).not.toBeNull();
  });

  it('passes type="submit" through, forwards ref, and passes native attributes', () => {
    const objectRef = createRef<HTMLButtonElement>();
    render(
      <IconButton aria-label="Search" type="submit" ref={objectRef} id="b1" title="Search" data-probe="yes">
        {icon}
      </IconButton>,
    );
    const button = screen.getByRole('button', { name: 'Search' });
    expect(button.getAttribute('type')).toBe('submit');
    expect(objectRef.current).toBe(button);
    expect(button.getAttribute('id')).toBe('b1');
    expect(button.getAttribute('data-probe')).toBe('yes');
  });

  it('forwards a callback ref', () => {
    const callback = vi.fn();
    render(
      <IconButton aria-label="Close" ref={callback}>
        {icon}
      </IconButton>,
    );
    expect(callback).toHaveBeenCalledWith(screen.getByRole('button', { name: 'Close' }));
  });

  it('writes no inline style, whatever the size', () => {
    for (const size of BUTTON_SIZES) {
      const { unmount } = render(
        <IconButton aria-label="Close" size={size} loading>
          {icon}
        </IconButton>,
      );
      expect(document.querySelectorAll('[style]')).toHaveLength(0);
      unmount();
    }
  });
});

describe('IconButton class contract', () => {
  it('adds ds-icon-button and ds-icon-button--<size> after the Button classes and before a caller class', () => {
    render(
      <>
        <IconButton aria-label="One">{icon}</IconButton>
        <IconButton aria-label="Two" size="sm" variant="secondary" className="extra">
          {icon}
        </IconButton>
      </>,
    );
    expect(screen.getByRole('button', { name: 'One' }).className).toBe('ds-button ds-button--primary ds-button--md ds-icon-button ds-icon-button--md');
    expect(screen.getByRole('button', { name: 'Two' }).className).toBe('ds-button ds-button--secondary ds-button--sm ds-icon-button ds-icon-button--sm extra');
  });
});

describe('IconButton activation and states (the same as Button)', () => {
  it('click, Enter and Space each fire onClick exactly once', async () => {
    const user = userEvent.setup();
    const onClick = vi.fn();
    render(
      <IconButton aria-label="Go" onClick={onClick}>
        {icon}
      </IconButton>,
    );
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

  it('a disabled icon button fires nothing, is not focusable and is natively disabled', async () => {
    const user = userEvent.setup();
    const onClick = vi.fn();
    render(
      <IconButton aria-label="Go" disabled onClick={onClick}>
        {icon}
      </IconButton>,
    );
    const button = screen.getByRole('button', { name: 'Go' });
    await user.click(button);
    await user.tab();
    await user.keyboard('{Enter}');
    expect(onClick).not.toHaveBeenCalled();
    expect(button.hasAttribute('disabled')).toBe(true);
    expect(document.activeElement).not.toBe(button);
  });

  it('a loading icon button announces aria-busy and aria-disabled, stays focusable, keeps its name and fires nothing', async () => {
    const user = userEvent.setup();
    const onClick = vi.fn();
    render(
      <IconButton aria-label="Save" loading onClick={onClick}>
        {icon}
      </IconButton>,
    );
    const button = screen.getByRole('button', { name: 'Save' });
    expect(button.getAttribute('aria-busy')).toBe('true');
    expect(button.getAttribute('aria-disabled')).toBe('true');
    expect(button.hasAttribute('disabled')).toBe(false);
    await user.tab();
    expect(document.activeElement).toBe(button);
    await user.click(button);
    await user.keyboard('{Enter}');
    expect(onClick).not.toHaveBeenCalled();
    expectAccessibleName(button, 'Save');
  });

  it('while loading, the spinner replaces the icon (the box keeps its shape: no icon slot beside the spinner), and the icon is back when idle', () => {
    const { rerender } = render(<IconButton aria-label="Save" loading>{icon}</IconButton>);
    const button = screen.getByRole('button', { name: 'Save' });
    expect(button.querySelector('.ds-button__spinner')).not.toBeNull();
    expect(button.querySelector('.ds-button__icon')).toBeNull();
    expect(screen.queryByTestId('icon')).toBeNull();
    rerender(<IconButton aria-label="Save">{icon}</IconButton>);
    expect(button.querySelector('.ds-button__spinner')).toBeNull();
    expect(button.querySelector('.ds-button__icon')).not.toBeNull();
  });

  it('carries no aria-busy and no aria-disabled when idle', () => {
    render(<IconButton aria-label="Save">{icon}</IconButton>);
    const button = screen.getByRole('button', { name: 'Save' });
    expect(button.hasAttribute('aria-busy')).toBe(false);
    expect(button.hasAttribute('aria-disabled')).toBe(false);
  });
});

describe('IconButton slots at run time', () => {
  it('leadingIcon and trailingIcon that arrive through a spread (the types refuse them, a spread does not check) are dropped: the child is the only icon', () => {
    const fromButton = { 'aria-label': 'Close', leadingIcon: <svg data-testid="lead" />, trailingIcon: <svg data-testid="trail" /> };
    render(<IconButton {...fromButton}>{icon}</IconButton>);
    const button = screen.getByRole('button', { name: 'Close' });
    expect(screen.queryByTestId('lead')).toBeNull();
    expect(screen.queryByTestId('trail')).toBeNull();
    expect(button.querySelectorAll('.ds-button__icon')).toHaveLength(1);
    expect(button.querySelector('.ds-button__icon')?.contains(screen.getByTestId('icon'))).toBe(true);
  });
});

describe('IconButton with no usable name at run time', () => {
  afterEach(() => {
    vi.unstubAllEnvs();
    vi.restoreAllMocks();
  });
  const spy = () => vi.spyOn(console, 'error').mockImplementation(() => undefined);
  const emptyText: string = '';
  const blank: string = '  ';

  it('reports once with console.error naming the component, and renders what it was given', () => {
    const error = spy();
    const { container, rerender } = render(<IconButton aria-label={emptyText}>{icon}</IconButton>);
    expect(error).toHaveBeenCalledTimes(1);
    const message = String(error.mock.calls[0]?.[0]);
    expect(message).toContain('IconButton');
    expect(message).toMatch(/no accessible name/);
    expect(message).toMatch(/aria-label/);
    expect(message, 'an icon is not a name: the message offers the attributes only').not.toMatch(/no content/);
    expect(container.querySelector('button')).not.toBeNull();
    rerender(<IconButton aria-label={emptyText}>{icon}</IconButton>);
    expect(error, 'a re-render of the same instance does not report again').toHaveBeenCalledTimes(1);
  });

  it('reports once under StrictMode too: its simulated unmount and remount of the effects does not report a second time', () => {
    const error = spy();
    const { rerender } = render(<StrictMode><IconButton aria-label={emptyText}>{icon}</IconButton></StrictMode>);
    expect(error).toHaveBeenCalledTimes(1);
    expect(String(error.mock.calls[0]?.[0])).toContain('IconButton');
    rerender(<StrictMode><IconButton aria-label={emptyText}>{icon}</IconButton></StrictMode>);
    expect(error, 'a re-render under StrictMode does not report again').toHaveBeenCalledTimes(1);
  });

  it('an empty or blank aria-label or aria-labelledby is no name', () => {
    const error = spy();
    render(<><IconButton aria-label={emptyText}>{icon}</IconButton><IconButton aria-labelledby={blank}>{icon}</IconButton></>);
    expect(error).toHaveBeenCalledTimes(2);
  });

  it('a named control reports nothing', () => {
    const error = spy();
    render(<><IconButton aria-label="Close">{icon}</IconButton><IconButton aria-labelledby="x">{icon}</IconButton></>);
    expect(error).not.toHaveBeenCalled();
  });

  it('is silent in production and never throws', () => {
    vi.stubEnv('NODE_ENV', 'production');
    const error = spy();
    expect(() => render(<IconButton aria-label={emptyText}>{icon}</IconButton>)).not.toThrow();
    expect(error).not.toHaveBeenCalled();
  });
});
