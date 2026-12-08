// provenance: candidate; ttl: 2027-06-30; subject: the Vue Button has the same classes, variants, sizes, states and accessibility contract as the React Button of the design system
import { render, screen } from '@testing-library/vue';
import { userEvent } from '@testing-library/user-event';
import { describe, expect, it, vi } from 'vitest';
import { h } from 'vue';
import Button, { BUTTON_SIZES, BUTTON_VARIANTS } from '../src/ui/Button.vue';

describe('Button (parity with the React Button)', () => {
  it('is a native button of type button, primary and md by default, with the design-system classes', () => {
    render(Button, { slots: { default: 'Save' } });
    const b = screen.getByRole('button', { name: 'Save' });
    expect(b.tagName).toBe('BUTTON');
    expect(b.getAttribute('type')).toBe('button');
    expect(b.className).toBe('ds-button ds-button--primary ds-button--md');
    expect(b.hasAttribute('aria-busy')).toBe(false);
    expect(b.hasAttribute('aria-disabled')).toBe(false);
    expect(b.querySelector('.ds-button__label')?.textContent).toBe('Save');
  });

  it('has exactly the variants and sizes the React Button has, one class each', () => {
    expect([...BUTTON_VARIANTS]).toEqual(['primary', 'secondary', 'destructive']);
    expect([...BUTTON_SIZES]).toEqual(['sm', 'md', 'lg', 'xl']);
    for (const variant of BUTTON_VARIANTS) {
      for (const size of BUTTON_SIZES) {
        const { unmount } = render(Button, { props: { variant, size }, slots: { default: 'x' } });
        expect(screen.getByRole('button').className).toBe(`ds-button ds-button--${variant} ds-button--${size}`);
        unmount();
      }
    }
  });

  it('type is passed through (submit)', () => {
    render(Button, { props: { type: 'submit' }, slots: { default: 'Go' } });
    expect(screen.getByRole('button').getAttribute('type')).toBe('submit');
  });

  it('emits click on a click, and Enter and Space activate it (the browser button)', async () => {
    const user = userEvent.setup();
    const onClick = vi.fn();
    render(Button, { attrs: { onClick }, slots: { default: 'Go' } });
    await user.click(screen.getByRole('button'));
    await user.keyboard('{Enter}');
    await user.keyboard(' ');
    expect(onClick).toHaveBeenCalledTimes(3);
  });

  it('loading: busy, aria-disabled, still focusable (not disabled), no click, no form submit', async () => {
    const user = userEvent.setup();
    const onClick = vi.fn();
    const onSubmit = vi.fn((event: Event) => event.preventDefault());
    const Form = { setup: () => () => h('form', { onSubmit }, [h(Button, { type: 'submit', loading: true, onClick }, { default: () => 'Send' })]) };
    render(Form);
    const b = screen.getByRole('button', { name: 'Send' });
    expect(b.getAttribute('aria-busy')).toBe('true');
    expect(b.getAttribute('aria-disabled')).toBe('true');
    expect(b.hasAttribute('disabled')).toBe(false);
    expect(b.className).toContain('ds-button--loading');
    await user.click(b);
    expect(onClick).not.toHaveBeenCalled();
    expect(onSubmit).not.toHaveBeenCalled();
    b.focus();
    expect(document.activeElement).toBe(b);
  });

  it('loading with a label only: the spinner sits beside the label; with a leading icon it takes the icon slot', () => {
    const a = render(Button, { props: { loading: true }, slots: { default: 'Save' } });
    expect(a.container.querySelectorAll('.ds-button__spinner')).toHaveLength(1);
    expect(a.container.querySelector('.ds-button > .ds-button__spinner')).not.toBeNull();
    a.unmount();
    const b = render(Button, { props: { loading: true }, slots: { default: 'Save', leadingIcon: '+' } });
    expect(b.container.querySelector('.ds-button > .ds-button__spinner')).toBeNull();
    expect(b.container.querySelector('.ds-button__icon--busy .ds-button__spinner')).not.toBeNull();
    b.unmount();
    const c = render(Button, { props: { loading: true }, slots: { trailingIcon: '>' } });
    expect(c.container.querySelector('.ds-button__icon--busy .ds-button__spinner')).not.toBeNull();
  });

  it('icons are decorative (aria-hidden) and the accessible name is the label alone', () => {
    render(Button, { slots: { default: 'Save', leadingIcon: '+', trailingIcon: '>' } });
    const b = screen.getByRole('button', { name: 'Save' });
    const icons = b.querySelectorAll('.ds-button__icon');
    expect(icons).toHaveLength(2);
    for (const icon of icons) expect(icon.getAttribute('aria-hidden')).toBe('true');
  });

  it('an empty slot is no label and no icon (React renders nothing for null, false and the empty string)', () => {
    const { container } = render(Button, { slots: { default: () => '', leadingIcon: () => [] } });
    expect(container.querySelector('.ds-button__label')).toBeNull();
    expect(container.querySelector('.ds-button__icon')).toBeNull();
  });

  it('loading: the component wins over a caller\'s aria-busy and aria-disabled (a busy button never announces itself as enabled)', () => {
    render(Button, { props: { loading: true }, attrs: { 'aria-busy': 'false', 'aria-disabled': 'false' }, slots: { default: 'Save' } });
    const b = screen.getByRole('button', { name: 'Save' });
    expect(b.getAttribute('aria-busy')).toBe('true');
    expect(b.getAttribute('aria-disabled')).toBe('true');
  });

  it('not loading: a caller\'s aria-busy and aria-disabled pass through (React: rest[\'aria-...\'])', () => {
    render(Button, { attrs: { 'aria-busy': 'true', 'aria-disabled': 'true' }, slots: { default: 'Save' } });
    const b = screen.getByRole('button', { name: 'Save' });
    expect(b.getAttribute('aria-busy')).toBe('true');
    expect(b.getAttribute('aria-disabled')).toBe('true');
  });

  it('class and an event listener from the caller still reach the button', async () => {
    const user = userEvent.setup();
    const onFocus = vi.fn();
    render(Button, { attrs: { class: 'extra', onFocus }, slots: { default: 'Save' } });
    const b = screen.getByRole('button', { name: 'Save' });
    expect(b.className).toBe('extra ds-button ds-button--primary ds-button--md');
    await user.tab();
    expect(onFocus).toHaveBeenCalledTimes(1);
  });

  it('passes other attributes through to the button element', () => {
    render(Button, { attrs: { 'aria-label': 'Close', id: 'c', 'data-x': '1' } });
    const b = screen.getByRole('button', { name: 'Close' });
    expect(b.id).toBe('c');
    expect(b.getAttribute('data-x')).toBe('1');
  });
});
