// provenance: candidate; ttl: 2027-06-30; subject: RadioGroup is a fieldset named by its legend holding native radios that share one name, with the group's required, hint, error, disabled, controlled and uncontrolled state, and no key handler or tabindex of its own; pinning: true
import { act, render, screen } from '@testing-library/react';
import { userEvent } from '@testing-library/user-event';
import { StrictMode, createRef, useState } from 'react';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { expectAccessibleName } from '../../../test/support/a11y.ts';
import { descriptionOf, inputOf } from '../../../test/support/form.ts';
import { reactProps } from '../../../test/support/rendered.ts';
import { RADIO_GROUP_ORIENTATIONS, Radio, RadioGroup } from './RadioGroup.tsx';

const radios = (): HTMLInputElement[] => screen.getAllByRole('radio').map(inputOf);
const pair = (props: Partial<Parameters<typeof RadioGroup>[0]> = {}) => (
  <RadioGroup legend="Plan" {...props}>
    <Radio value="free">Free</Radio>
    <Radio value="pro">Pro</Radio>
  </RadioGroup>
);

describe('RadioGroup element', () => {
  it('is a fieldset exposed as a radio group, named by its legend, holding native radios named by their labels', () => {
    render(pair());
    const group = screen.getByRole('radiogroup', { name: 'Plan' });
    expect(group.tagName).toBe('FIELDSET');
    expect(group.getAttribute('role')).toBe('radiogroup');
    expect(group.firstElementChild?.tagName).toBe('LEGEND');
    expectAccessibleName(group, 'Plan');
    for (const [i, label] of ['Free', 'Pro'].entries()) {
      const radio = radios()[i];
      expect(radio?.getAttribute('type')).toBe('radio');
      expect(radio?.hasAttribute('role')).toBe(false);
      expectAccessibleName(screen.getByRole('radio', { name: label }), label);
    }
    expect(document.querySelector('[role="radio"]')).toBeNull();
  });

  it('is named by aria-label only on an option that has no visible label', () => {
    render(
      <RadioGroup legend="Row">
        <Radio value="a" aria-label="Choose row 3" />
      </RadioGroup>,
    );
    expectAccessibleName(screen.getByRole('radio'), 'Choose row 3');
    expect(document.querySelector('.ds-radio-group__label')).toBeNull();
  });

  it('has the class contract: ds-radio-group on the fieldset, ds-radio-group__option on each label, a caller class last', () => {
    const { container } = render(pair({ className: 'extra' }));
    expect(container.firstElementChild?.className).toBe('ds-radio-group ds-radio-group--block extra');
    expect(container.querySelectorAll('label.ds-radio-group__option')).toHaveLength(2);
    expect(radios()[0]?.className).toBe('ds-radio-group__control');
  });

  it('puts the caller props on the fieldset, the radios on the inputs, and writes no inline style', () => {
    const ref = createRef<HTMLFieldSetElement>();
    render(
      <RadioGroup legend="Plan" ref={ref} id="plan" data-probe="yes">
        <Radio value="free" data-option="yes">
          Free
        </Radio>
      </RadioGroup>,
    );
    expect(ref.current).toBe(screen.getByRole('radiogroup'));
    expect(ref.current?.getAttribute('data-probe')).toBe('yes');
    expect(radios()[0]?.getAttribute('data-option')).toBe('yes');
    expect(document.querySelectorAll('[style]')).toHaveLength(0);
  });

  it('owns its role and its invalid state: a caller cannot replace them', () => {
    const fromJavaScript: Record<string, string> = { role: 'group', 'aria-invalid': 'true', 'aria-labelledby': 'elsewhere' };
    render(pair(fromJavaScript));
    const group = screen.getByRole('radiogroup', { name: 'Plan' });
    expect(group.hasAttribute('aria-invalid')).toBe(false);
  });

  it('the options follow orientation: block by default, inline on request, block for anything else', () => {
    expect(RADIO_GROUP_ORIENTATIONS).toEqual(['block', 'inline']);
    const { container, rerender } = render(pair());
    expect(container.firstElementChild?.className).toContain('ds-radio-group--block');
    rerender(pair({ orientation: 'inline' }));
    expect(container.firstElementChild?.className).toContain('ds-radio-group--inline');
    const fromJavaScript: Record<string, string> = { orientation: 'diagonal' };
    rerender(pair(fromJavaScript));
    expect(container.firstElementChild?.className).toContain('ds-radio-group--block');
  });
});

describe('RadioGroup shared name', () => {
  it('gives every option the same name, generated when the caller gives none', () => {
    render(pair());
    const names = new Set(radios().map((r) => r.name));
    expect(names.size).toBe(1);
    expect([...names][0]).not.toBe('');
  });

  it('uses the caller name when given', () => {
    render(pair({ name: 'plan' }));
    expect(radios().map((r) => r.name)).toEqual(['plan', 'plan']);
  });

  it('two groups on a page never merge: separate generated names, separate selections', async () => {
    const user = userEvent.setup();
    render(
      <>
        <RadioGroup legend="First">
          <Radio value="a">First A</Radio>
          <Radio value="b">First B</Radio>
        </RadioGroup>
        <RadioGroup legend="Second">
          <Radio value="a">Second A</Radio>
          <Radio value="b">Second B</Radio>
        </RadioGroup>
      </>,
    );
    const all = radios();
    expect(all[0]?.name).toBe(all[1]?.name);
    expect(all[2]?.name).toBe(all[3]?.name);
    expect(all[0]?.name).not.toBe(all[2]?.name);
    await user.click(screen.getByLabelText('First A'));
    await user.click(screen.getByLabelText('Second B'));
    expect(all.map((r) => r.checked)).toEqual([true, false, false, true]);
  });
});

describe('RadioGroup keyboard and focus belong to the browser', () => {
  it('sets no tabindex anywhere and no key handler or tabIndex prop on the fieldset, the legend, a label or an option', () => {
    const { container } = render(pair({ defaultValue: 'free' }));
    expect(document.querySelectorAll('[tabindex]')).toHaveLength(0);
    const fieldset = container.firstElementChild;
    const elements = [fieldset, ...(fieldset?.querySelectorAll('*') ?? [])];
    expect(elements.length).toBeGreaterThan(8);
    for (const el of elements) {
      if (el === undefined || el === null) throw new Error('no element');
      const props = reactProps(el);
      expect(props, `${el.localName}: React props are readable (else this check is vacuous)`).toBeDefined();
      expect(Object.keys(props ?? {}).filter((k) => /^onKey|^tabIndex$/.test(k)), el.localName).toEqual([]);
    }
  });

  it('one Tab reaches the group and the arrow keys move the selection (the radios share a name, so the platform does it)', async () => {
    const user = userEvent.setup();
    render(
      <>
        {pair({ defaultValue: 'free' })}
        <button type="button">After</button>
      </>,
    );
    await user.tab();
    expect(document.activeElement).toBe(screen.getByRole('radio', { name: 'Free' }));
    await user.keyboard('{ArrowDown}');
    expect(screen.getByRole('radio', { name: 'Pro' })).toHaveProperty('checked', true);
    await user.tab();
    expect(document.activeElement).toBe(screen.getByRole('button', { name: 'After' }));
  });
});

describe('RadioGroup required, hint and error belong to the group', () => {
  it('required is written on every option, marked in the legend without changing the name, and not as an aria attribute', () => {
    render(pair({ required: true }));
    expect(radios().map((r) => r.required)).toEqual([true, true]);
    expect(screen.getByRole('radiogroup').hasAttribute('aria-required')).toBe(false);
    expect(screen.getByRole('radiogroup', { name: 'Plan' })).toBeTruthy();
    expect(document.querySelector('.ds-radio-group__required')?.getAttribute('aria-hidden')).toBe('true');
  });

  it('not required: no required attribute and no marker', () => {
    render(pair());
    expect(radios().map((r) => r.required)).toEqual([false, false]);
    expect(document.querySelector('.ds-radio-group__required')).toBeNull();
  });

  it('a required group is satisfied by any one option (native constraint validation)', async () => {
    const user = userEvent.setup();
    render(<form>{pair({ required: true })}</form>);
    const form = document.querySelector('form');
    expect(form?.checkValidity()).toBe(false);
    await user.click(screen.getByLabelText('Pro'));
    expect(form?.checkValidity()).toBe(true);
  });

  it('describes the group by its hint, in the hint element, not on the options', () => {
    render(pair({ hint: 'You can change it later' }));
    const group = screen.getByRole('radiogroup');
    expect(descriptionOf(group)).toEqual(['You can change it later']);
    for (const r of radios()) expect(r.hasAttribute('aria-describedby')).toBe(false);
  });

  it('describes the group by its error, marks the GROUP invalid (never an option) and announces an alert', () => {
    render(pair({ error: 'Pick a plan' }));
    const group = screen.getByRole('radiogroup');
    expect(group.getAttribute('aria-invalid')).toBe('true');
    expect(descriptionOf(group)).toEqual(['Pick a plan']);
    expect(screen.getByRole('alert').textContent).toBe('Pick a plan');
    for (const r of radios()) {
      expect(r.hasAttribute('aria-invalid')).toBe(false);
      expect(r.hasAttribute('aria-describedby')).toBe(false);
    }
  });

  it('describes by a caller description, then the hint, then the error', () => {
    render(
      <>
        <p id="note">Note</p>
        {pair({ 'aria-describedby': 'note', hint: 'Hint', error: 'Error' })}
      </>,
    );
    expect(descriptionOf(screen.getByRole('radiogroup'))).toEqual(['Note', 'Hint', 'Error']);
  });

  it('carries no aria-invalid and no aria-describedby while valid, and never aria-invalid="false"', () => {
    const { rerender } = render(pair());
    const group = screen.getByRole('radiogroup');
    expect(group.hasAttribute('aria-invalid')).toBe(false);
    expect(group.hasAttribute('aria-describedby')).toBe(false);
    rerender(pair({ error: 'Bad' }));
    expect(group.getAttribute('aria-invalid')).toBe('true');
    rerender(pair());
    expect(group.hasAttribute('aria-invalid')).toBe(false);
    expect(screen.queryByRole('alert')).toBeNull();
  });

  it('an empty error or hint string is none', () => {
    render(pair({ error: '', hint: '' }));
    expect(screen.getByRole('radiogroup').hasAttribute('aria-describedby')).toBe(false);
    expect(document.querySelector('.ds-radio-group__hint')).toBeNull();
    expect(screen.queryByRole('alert')).toBeNull();
  });

  it('announcing an error does not move focus', async () => {
    const user = userEvent.setup();
    const { rerender } = render(
      <>
        <button type="button">Elsewhere</button>
        {pair()}
      </>,
    );
    await user.click(screen.getByRole('button', { name: 'Elsewhere' }));
    rerender(
      <>
        <button type="button">Elsewhere</button>
        {pair({ error: 'Bad' })}
      </>,
    );
    expect(document.activeElement).toBe(screen.getByRole('button', { name: 'Elsewhere' }));
  });
});

describe('RadioGroup disabled', () => {
  it('a disabled group disables every option natively and nothing can be chosen', async () => {
    const user = userEvent.setup();
    const onChange = vi.fn();
    render(pair({ disabled: true, onChange }));
    for (const r of radios()) {
      expect(r.matches(':disabled')).toBe(true);
      expect(r.hasAttribute('disabled')).toBe(false);
    }
    await user.click(screen.getByText('Pro'));
    await user.tab();
    expect(radios().map((r) => r.checked)).toEqual([false, false]);
    expect(document.activeElement).not.toBe(radios()[0]);
    expect(onChange).not.toHaveBeenCalled();
  });

  it('an option cannot be re-enabled individually inside a disabled group (disabled={false} changes nothing)', async () => {
    const user = userEvent.setup();
    const onChange = vi.fn();
    render(
      <RadioGroup legend="Plan" disabled onChange={onChange}>
        <Radio value="free" disabled={false}>
          Free
        </Radio>
        <Radio value="pro">Pro</Radio>
      </RadioGroup>,
    );
    const first = radios()[0];
    expect(first?.disabled).toBe(false);
    expect(first?.matches(':disabled')).toBe(true);
    await user.click(screen.getByText('Free'));
    expect(first?.checked).toBe(false);
    expect(onChange).not.toHaveBeenCalled();
  });

  it('a single disabled option is skipped and cannot be chosen, the others still work', async () => {
    const user = userEvent.setup();
    render(
      <RadioGroup legend="Plan">
        <Radio value="free">Free</Radio>
        <Radio value="pro" disabled>
          Pro
        </Radio>
        <Radio value="team">Team</Radio>
      </RadioGroup>,
    );
    await user.click(screen.getByText('Pro'));
    expect(radios().map((r) => r.checked)).toEqual([false, false, false]);
    await user.click(screen.getByText('Team'));
    expect(radios().map((r) => r.checked)).toEqual([false, false, true]);
    expect(document.querySelectorAll('.ds-radio-group__option--disabled')).toHaveLength(1);
  });
});

describe('RadioGroup controlled and uncontrolled', () => {
  it('uncontrolled: starts from defaultValue and follows the user, calling onChange with the new option', async () => {
    const user = userEvent.setup();
    const onChange = vi.fn();
    render(pair({ defaultValue: 'free', onChange }));
    expect(radios().map((r) => r.checked)).toEqual([true, false]);
    await user.click(screen.getByLabelText('Pro'));
    expect(radios().map((r) => r.checked)).toEqual([false, true]);
    expect(onChange).toHaveBeenCalledTimes(1);
    expect(inputOf(onChange.mock.calls[0]?.[0].target).value).toBe('pro');
  });

  it('uncontrolled with no default: nothing is selected', () => {
    render(pair());
    expect(radios().map((r) => r.checked)).toEqual([false, false]);
  });

  it('controlled: follows the value prop, and only a parent update changes it', async () => {
    const user = userEvent.setup();
    const seen: string[] = [];
    function Parent({ lock }: { lock: boolean }) {
      const [value, setValue] = useState('free');
      return pair({
        value,
        onChange: (event) => {
          seen.push(event.target.value);
          if (!lock) setValue(event.target.value);
        },
      });
    }
    const { rerender } = render(<Parent lock />);
    await user.click(screen.getByLabelText('Pro'));
    expect(seen).toEqual(['pro']);
    expect(radios().map((r) => r.checked)).toEqual([true, false]);
    rerender(<Parent lock={false} />);
    await user.click(screen.getByLabelText('Pro'));
    expect(radios().map((r) => r.checked)).toEqual([false, true]);
  });

  it('controlled with the empty value: nothing is selected', () => {
    render(pair({ value: '', onChange: () => undefined }));
    expect(radios().map((r) => r.checked)).toEqual([false, false]);
  });

  it('a controlled group with no onChange raises no read-only warning (the group always has a handler)', () => {
    const error = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    render(pair({ value: 'free' }));
    expect(error).not.toHaveBeenCalled();
    error.mockRestore();
  });

  it('an option onChange runs as well as the group onChange', async () => {
    const user = userEvent.setup();
    const own = vi.fn();
    const group = vi.fn();
    render(
      <RadioGroup legend="Plan" onChange={group}>
        <Radio value="free" onChange={own}>
          Free
        </Radio>
      </RadioGroup>,
    );
    await user.click(screen.getByLabelText('Free'));
    expect(own).toHaveBeenCalledTimes(1);
    expect(group).toHaveBeenCalledTimes(1);
  });

  it('forwards ref to the native input of an option', () => {
    const ref = createRef<HTMLInputElement>();
    render(
      <RadioGroup legend="Plan">
        <Radio value="free" ref={ref}>
          Free
        </Radio>
      </RadioGroup>,
    );
    expect(ref.current).toBe(screen.getByRole('radio'));
  });

  it('owns type, role, name and required on an option: a caller cannot change them', () => {
    const fromJavaScript: Record<string, unknown> = { type: 'text', role: 'switch', name: 'other', required: false };
    render(
      <RadioGroup legend="Plan" name="plan" required>
        <Radio value="free" {...fromJavaScript}>
          Free
        </Radio>
      </RadioGroup>,
    );
    const radio = radios()[0];
    expect(radio?.getAttribute('type')).toBe('radio');
    expect(radio?.hasAttribute('role')).toBe(false);
    expect([radio?.name, radio?.required]).toEqual(['plan', true]);
  });

  it('an option on its own still renders a native radio with its value (no group, no selection state)', () => {
    render(<Radio value="solo">Solo</Radio>);
    expect(inputOf(screen.getByRole('radio', { name: 'Solo' })).value).toBe('solo');
  });
});

describe('RadioGroup uncontrolled selection survives a remount of an option', () => {
  function Toggling() {
    const [shown, setShown] = useState(true);
    return (
      <>
        <button type="button" onClick={() => setShown((v) => !v)}>
          toggle pro
        </button>
        <RadioGroup legend="Plan" defaultValue="pro">
          <Radio value="free">Free</Radio>
          {shown ? <Radio value="pro">Pro</Radio> : null}
        </RadioGroup>
      </>
    );
  }

  it('the user picks Free, the Pro option is removed and added again: Free stays selected and Pro does not take the choice back', async () => {
    const user = userEvent.setup();
    render(<Toggling />);
    expect(radios().map((r) => r.checked)).toEqual([false, true]);
    await user.click(screen.getByLabelText('Free'));
    await user.click(screen.getByRole('button', { name: 'toggle pro' }));
    await user.click(screen.getByRole('button', { name: 'toggle pro' }));
    expect(radios().map((r) => [r.value, r.checked])).toEqual([['free', true], ['pro', false]]);
  });

  it('an option that was never touched and is remounted still shows the default', async () => {
    const user = userEvent.setup();
    render(<Toggling />);
    await user.click(screen.getByRole('button', { name: 'toggle pro' }));
    await user.click(screen.getByRole('button', { name: 'toggle pro' }));
    expect(radios().map((r) => [r.value, r.checked])).toEqual([['free', false], ['pro', true]]);
  });
});

describe('RadioGroup empty name, hint role and the option attributes the group owns', () => {
  it('an empty name is no name: the options share a generated one and two groups still never merge', () => {
    render(
      <>
        {pair({ name: '' })}
        {pair({ name: '', legend: 'Other' })}
      </>,
    );
    const names = radios().map((r) => r.name);
    expect(names.every((n) => n !== '')).toBe(true);
    expect(names[0]).toBe(names[1]);
    expect(names[2]).toBe(names[3]);
    expect(names[0]).not.toBe(names[2]);
  });

  it('the hint has no role: only the error is a live region', () => {
    const { container } = render(pair({ hint: 'Later' }));
    expect(container.querySelector('.ds-radio-group__hint')?.hasAttribute('role')).toBe(false);
    for (const role of ['alert', 'status', 'log']) expect(screen.queryByRole(role)).toBeNull();
  });

  it('aria-invalid and aria-required passed to an option (a cast) are dropped: they belong to the group', () => {
    const fromJavaScript: Record<string, unknown> = { 'aria-invalid': 'true', 'aria-required': 'true' };
    render(
      <RadioGroup legend="Plan">
        <Radio value="free" {...fromJavaScript}>
          Free
        </Radio>
      </RadioGroup>,
    );
    const radio = radios()[0];
    expect(radio?.hasAttribute('aria-invalid')).toBe(false);
    expect(radio?.hasAttribute('aria-required')).toBe(false);
  });

  it("an option's own onChange runs first, then the group's", async () => {
    const user = userEvent.setup();
    const order: string[] = [];
    render(
      <RadioGroup legend="Plan" onChange={() => order.push('group')}>
        <Radio value="free" onChange={() => order.push('option')}>
          Free
        </Radio>
      </RadioGroup>,
    );
    await user.click(screen.getByLabelText('Free'));
    expect(order).toEqual(['option', 'group']);
  });
});

describe('RadioGroup and a native form reset', () => {
  afterEach(() => {
    vi.restoreAllMocks();
  });
  const settle = () => act(async () => { await new Promise((resolve) => setTimeout(resolve, 10)); });
  const reset = async (form: HTMLFormElement) => {
    act(() => form.reset());
    await settle();
  };
  const formOf = (container: HTMLElement): HTMLFormElement => {
    const form = container.querySelector('form');
    if (!form) throw new Error('no form');
    return form;
  };
  const checked = () => radios().map((r) => r.checked);
  const submitted = (form: HTMLFormElement, name: string) => new FormData(form).get(name);
  // React itself listens for `reset` on its root: only the listeners put on a FORM count here.
  const resetListeners = (spy: { mock: { calls: unknown[][]; contexts: unknown[] } }) => spy.mock.calls.filter((call, i) => call[0] === 'reset' && spy.mock.contexts[i] instanceof HTMLFormElement).length;

  it('uncontrolled: a reset returns the group to defaultValue, the DOM and the submitted value agree', async () => {
    const user = userEvent.setup();
    const { container } = render(<form>{pair({ defaultValue: 'free', name: 'plan' })}</form>);
    const form = formOf(container);
    await user.click(screen.getByLabelText('Pro'));
    expect(checked()).toEqual([false, true]);
    expect(submitted(form, 'plan')).toBe('pro');
    await reset(form);
    expect(checked()).toEqual([true, false]);
    expect(submitted(form, 'plan')).toBe('free');
    await user.click(screen.getByLabelText('Pro'));
    expect(checked()).toEqual([false, true]);
  });

  it('uncontrolled with no default: a reset leaves nothing selected', async () => {
    const user = userEvent.setup();
    const { container } = render(<form>{pair({ name: 'plan' })}</form>);
    const form = formOf(container);
    await user.click(screen.getByLabelText('Pro'));
    await reset(form);
    expect(checked()).toEqual([false, false]);
    expect(submitted(form, 'plan')).toBeNull();
  });

  it('a cancelled reset keeps the selection', async () => {
    const user = userEvent.setup();
    const { container } = render(<form>{pair({ defaultValue: 'free', name: 'plan' })}</form>);
    const form = formOf(container);
    form.addEventListener('reset', (event) => event.preventDefault());
    await user.click(screen.getByLabelText('Pro'));
    await reset(form);
    expect(checked()).toEqual([false, true]);
    expect(submitted(form, 'plan')).toBe('pro');
  });

  it('a reset cancelled by a listener that runs after the group (React onReset) keeps the selection too', async () => {
    const user = userEvent.setup();
    const { container } = render(<form onReset={(event) => event.preventDefault()}>{pair({ defaultValue: 'free' })}</form>);
    await user.click(screen.getByLabelText('Pro'));
    await reset(formOf(container));
    expect(checked()).toEqual([false, true]);
  });

  it('controlled: a reset changes nothing, calls no onChange and registers no reset listener', async () => {
    const onChange = vi.fn();
    const add = vi.spyOn(EventTarget.prototype, 'addEventListener');
    const { container } = render(<form>{pair({ value: 'pro', onChange, name: 'plan' })}</form>);
    expect(resetListeners(add)).toBe(0);
    await reset(formOf(container));
    expect(onChange).not.toHaveBeenCalled();
    expect(checked()).toEqual([false, true]);
  });

  it('uncontrolled: exactly one reset listener is added to the form owner, and removed again on unmount', () => {
    const add = vi.spyOn(EventTarget.prototype, 'addEventListener');
    const remove = vi.spyOn(EventTarget.prototype, 'removeEventListener');
    const { container, unmount } = render(<form>{pair({ defaultValue: 'free' })}</form>);
    const form = formOf(container);
    expect(resetListeners(add)).toBe(1);
        expect(resetListeners(remove)).toBe(0);
    unmount();
    expect(resetListeners(remove)).toBe(1);
    const onForm = (spy: typeof add) => spy.mock.calls.find((call, i) => call[0] === 'reset' && spy.mock.contexts[i] === form)?.[1];
    expect(onForm(remove)).toBe(onForm(add));
  });

  it('a reset after unmount, and one pending when it unmounts, update nothing', async () => {
    const error = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    const holder = document.createElement('form');
    document.body.append(holder);
    const { unmount } = render(pair({ defaultValue: 'free' }), { container: holder.appendChild(document.createElement('div')) });
    act(() => holder.reset());
    unmount();
    await settle();
    act(() => holder.reset());
    await settle();
    expect(error).not.toHaveBeenCalled();
    holder.remove();
  });

  it('a group associated with a form elsewhere by form= follows that form, and its options share the owner', async () => {
    const user = userEvent.setup();
    render(
      <>
        <form id="plans" />
        <div>{pair({ defaultValue: 'free', name: 'plan', form: 'plans' })}</div>
      </>,
    );
    const form = document.getElementById('plans');
    if (!(form instanceof HTMLFormElement)) throw new Error('no form');
    expect(radios().map((r) => r.form)).toEqual([form, form]);
    await user.click(screen.getByLabelText('Pro'));
    expect(submitted(form, 'plan')).toBe('pro');
    await reset(form);
    expect(checked()).toEqual([true, false]);
    expect(submitted(form, 'plan')).toBe('free');
  });

  it('a group moved to another form by a changing form prop follows the new owner only', async () => {
    const user = userEvent.setup();
    const view = (form: string) => (
      <>
        <form id="a" />
        <form id="b" />
        {pair({ defaultValue: 'free', form })}
      </>
    );
    const { rerender } = render(view('a'));
    const [a, b] = ['a', 'b'].map((id) => document.getElementById(id));
    if (!(a instanceof HTMLFormElement) || !(b instanceof HTMLFormElement)) throw new Error('no forms');
    rerender(view('b'));
    await user.click(screen.getByLabelText('Pro'));
    await reset(a);
    expect(checked()).toEqual([false, true]);
    await reset(b);
    expect(checked()).toEqual([true, false]);
  });

  it('two groups in one form both reset', async () => {
    const user = userEvent.setup();
    const { container } = render(
      <form>
        {pair({ defaultValue: 'free', name: 'one', legend: 'One' })}
        {pair({ defaultValue: 'pro', name: 'two', legend: 'Two' })}
      </form>,
    );
    const form = formOf(container);
    const [a, b] = [screen.getByRole('radiogroup', { name: 'One' }), screen.getByRole('radiogroup', { name: 'Two' })];
    await user.click(a.querySelectorAll('input')[1] ?? a);
    await user.click(b.querySelectorAll('input')[0] ?? b);
    expect(submitted(form, 'one')).toBe('pro');
    expect(submitted(form, 'two')).toBe('free');
    await reset(form);
    expect(submitted(form, 'one')).toBe('free');
    expect(submitted(form, 'two')).toBe('pro');
    expect(checked()).toEqual([true, false, false, true]);
  });

  // The platform's default checkedness (`defaultChecked`) is what a native reset restores. React writes it only when a radio MOUNTS, so each
  // uncontrolled option keeps it equal to the group's default in a layout effect: these tests read the DOM and `FormData` the way a form does.
  const defaults = () => radios().map((r) => r.defaultChecked);
  const trio = (props: Partial<Parameters<typeof RadioGroup>[0]> = {}) => (
    <RadioGroup legend="Plan" name="plan" {...props}>
      <Radio value="free">Free</Radio>
      <Radio value="pro">Pro</Radio>
      <Radio value="team">Team</Radio>
    </RadioGroup>
  );

  it('a default that arrives after mount: the user picks Free, then Pro, a reset returns to the new default', async () => {
    const user = userEvent.setup();
    const { container, rerender } = render(<form>{pair({ name: 'plan' })}</form>);
    rerender(<form>{pair({ name: 'plan', defaultValue: 'pro' })}</form>);
    const form = formOf(container);
    await user.click(screen.getByLabelText('Free'));
    await user.click(screen.getByLabelText('Pro'));
    await user.click(screen.getByLabelText('Free'));
    await reset(form);
    expect(submitted(form, 'plan')).toBe('pro');
    expect(checked()).toEqual([false, true]);
  });

  function Remounting() {
    const [shown, setShown] = useState(true);
    return (
      <form>
        <button type="button" onClick={() => setShown((v) => !v)}>
          toggle pro
        </button>
        <RadioGroup legend="Plan" name="plan" defaultValue="free">
          <Radio value="free">Free</Radio>
          {shown ? <Radio value="pro">Pro</Radio> : null}
        </RadioGroup>
      </form>
    );
  }

  it('an option that was unmounted and mounted again after the user chose: a reset still returns to defaultValue', async () => {
    const user = userEvent.setup();
    const { container } = render(<Remounting />);
    const form = formOf(container);
    await user.click(screen.getByLabelText('Pro'));
    await user.click(screen.getByRole('button', { name: 'toggle pro' }));
    await user.click(screen.getByRole('button', { name: 'toggle pro' }));
    await user.click(screen.getByLabelText('Free'));
    await reset(form);
    expect(submitted(form, 'plan')).toBe('free');
    expect(checked()).toEqual([true, false]);
  });

  it('defaultValue changing after mount, then a reset: the NEW default (the effect depends on defaultValue)', async () => {
    const user = userEvent.setup();
    const { container, rerender } = render(<form>{pair({ name: 'plan', defaultValue: 'free' })}</form>);
    const form = formOf(container);
    rerender(<form>{pair({ name: 'plan', defaultValue: 'pro' })}</form>);
    expect(defaults()).toEqual([false, true]);
    await user.click(screen.getByLabelText('Free'));
    await reset(form);
    expect(submitted(form, 'plan')).toBe('pro');
    expect(checked()).toEqual([false, true]);
  });

  it('the native reset is already right at once: a SYNCHRONOUS FormData read right after form.reset() is the default, no timer wait', async () => {
    const user = userEvent.setup();
    const { container } = render(<form>{pair({ name: 'plan', defaultValue: 'free' })}</form>);
    const form = formOf(container);
    await user.click(screen.getByLabelText('Pro'));
    expect(submitted(form, 'plan')).toBe('pro');
    act(() => form.reset());
    expect(submitted(form, 'plan')).toBe('free');
    expect(checked()).toEqual([true, false]);
    await settle();
    expect(submitted(form, 'plan')).toBe('free');
  });

  it('the group state follows the reset: a later re-render keeps the default instead of putting the old choice back', async () => {
    const user = userEvent.setup();
    const { container, rerender } = render(<form>{pair({ name: 'plan', defaultValue: 'free' })}</form>);
    const form = formOf(container);
    await user.click(screen.getByLabelText('Pro'));
    await reset(form);
    rerender(<form>{pair({ name: 'plan', defaultValue: 'free', hint: 'a re-render' })}</form>);
    expect(checked()).toEqual([true, false]);
    expect(submitted(form, 'plan')).toBe('free');
  });

  it('setting the default checkedness never changes the current selection: pick Pro while the default is Free, change the default to Team, Pro stays selected', async () => {
    const user = userEvent.setup();
    const { container, rerender } = render(<form>{trio({ defaultValue: 'free' })}</form>);
    const form = formOf(container);
    await user.click(screen.getByLabelText('Pro'));
    expect(defaults()).toEqual([true, false, false]);
    rerender(<form>{trio({ defaultValue: 'team' })}</form>);
    expect(defaults()).toEqual([false, false, true]);
    expect(checked()).toEqual([false, true, false]);
    expect(submitted(form, 'plan')).toBe('pro');
    await reset(form);
    expect(checked()).toEqual([false, false, true]);
  });

  it('a controlled group leaves the options default checkedness alone (not the defaultValue) and a reset still does nothing', async () => {
    const { container } = render(<form>{trio({ value: 'pro', defaultValue: 'team', onChange: () => undefined })}</form>);
    const form = formOf(container);
    expect(defaults()[2], 'the ignored defaultValue is not written to the option').toBe(false);
    expect(checked()).toEqual([false, true, false]);
    await reset(form);
    expect(defaults()[2]).toBe(false);
    expect(checked()).toEqual([false, true, false]);
  });

  it('a group outside any form adds no listener and the caller ref still receives the fieldset', () => {
    const add = vi.spyOn(EventTarget.prototype, 'addEventListener');
    const ref = createRef<HTMLFieldSetElement>();
    const { unmount } = render(pair({ defaultValue: 'free', ref }));
    expect(resetListeners(add)).toBe(0);
    expect(ref.current?.tagName).toBe('FIELDSET');
    unmount();
    expect(ref.current).toBeNull();
  });
});

describe('Radio with no usable name at run time', () => {
  afterEach(() => {
    vi.unstubAllEnvs();
    vi.restoreAllMocks();
  });
  const spy = () => vi.spyOn(console, 'error').mockImplementation(() => undefined);
  const emptyText: string = '';
  const blank: string = '  ';

  it('reports once with console.error naming the component, and renders what it was given', () => {
    const error = spy();
    const { container, rerender } = render(<RadioGroup legend="Plan"><Radio value="a">{emptyText}</Radio></RadioGroup>);
    expect(error).toHaveBeenCalledTimes(1);
    const message = String(error.mock.calls[0]?.[0]);
    expect(message).toContain('Radio');
    expect(message).toMatch(/no accessible name/);
    expect(message).toMatch(/aria-label/);
    expect(container.querySelector('input')).not.toBeNull();
    rerender(<RadioGroup legend="Plan"><Radio value="a">{emptyText}</Radio></RadioGroup>);
    expect(error, 'a re-render of the same instance does not report again').toHaveBeenCalledTimes(1);
  });

  it('reports once under StrictMode too: its simulated unmount and remount of the effects does not report a second time', () => {
    const error = spy();
    const { rerender } = render(<StrictMode><RadioGroup legend="Plan"><Radio value="a">{emptyText}</Radio></RadioGroup></StrictMode>);
    expect(error).toHaveBeenCalledTimes(1);
    expect(String(error.mock.calls[0]?.[0])).toContain('Radio');
    rerender(<StrictMode><RadioGroup legend="Plan"><Radio value="a">{emptyText}</Radio></RadioGroup></StrictMode>);
    expect(error, 'a re-render under StrictMode does not report again').toHaveBeenCalledTimes(1);
  });

  it('an empty or blank aria-label or aria-labelledby is no name', () => {
    const error = spy();
    render(<><RadioGroup legend="Plan"><Radio value="a" aria-label={emptyText} /><Radio value="b" aria-labelledby={blank} /></RadioGroup></>);
    expect(error).toHaveBeenCalledTimes(2);
  });

  it('a named control reports nothing', () => {
    const error = spy();
    render(<><RadioGroup legend="Plan"><Radio value="a">A</Radio><Radio value="b" aria-label="B" /><Radio value="c" aria-labelledby="x" /><Radio value="d" aria-label={emptyText}>D</Radio></RadioGroup></>);
    expect(error).not.toHaveBeenCalled();
  });

  it('is silent in production and never throws', () => {
    vi.stubEnv('NODE_ENV', 'production');
    const error = spy();
    expect(() => render(<RadioGroup legend="Plan"><Radio value="a">{emptyText}</Radio></RadioGroup>)).not.toThrow();
    expect(error).not.toHaveBeenCalled();
  });
});

describe('RadioGroup switching between controlled and uncontrolled', () => {
  afterEach(() => {
    vi.unstubAllEnvs();
    vi.restoreAllMocks();
  });
  const spy = () => vi.spyOn(console, 'error').mockImplementation(() => undefined);
  const group = ({ value, defaultValue }: { value?: string | undefined; defaultValue?: string | undefined }) =>
    pair({ onChange: () => undefined, ...(value === undefined ? {} : { value }), ...(defaultValue === undefined ? {} : { defaultValue }) });
  const states = () => radios().map((r) => r.checked);

  it('controlled to uncontrolled: reports once, and the group keeps the LAST controlled value as its selection (not an older one)', () => {
    const error = spy();
    const { rerender } = render(group({ defaultValue: 'free', value: 'free' }));
    rerender(group({ defaultValue: 'free', value: 'pro' }));
    rerender(group({ defaultValue: undefined, value: undefined }));
    expect(states()).toEqual([false, true]);
    expect(error).toHaveBeenCalledTimes(1);
    const message = String(error.mock.calls[0]?.[0]);
    expect(message).toContain('RadioGroup changed from controlled to uncontrolled');
    rerender(group({ value: undefined }));
    expect(error, 'a re-render of the same state does not report again').toHaveBeenCalledTimes(1);
  });

  it('uncontrolled to controlled: reports once, naming the direction', () => {
    const error = spy();
    const { rerender } = render(group({ defaultValue: 'free' }));
    rerender(group({ value: 'pro' }));
    expect(states()).toEqual([false, true]);
    expect(error).toHaveBeenCalledTimes(1);
    expect(String(error.mock.calls[0]?.[0])).toContain('RadioGroup changed from uncontrolled to controlled');
  });

  it('reports once per direction under StrictMode, and nothing for a group that never switches', () => {
    const error = spy();
    const { rerender } = render(<StrictMode>{group({ value: 'pro' })}</StrictMode>);
    rerender(<StrictMode>{group({ value: 'free' })}</StrictMode>);
    expect(error).not.toHaveBeenCalled();
    rerender(<StrictMode>{group({ value: undefined })}</StrictMode>);
    expect(error).toHaveBeenCalledTimes(1);
    rerender(<StrictMode>{group({ value: 'pro' })}</StrictMode>);
    expect(error).toHaveBeenCalledTimes(2);
    rerender(<StrictMode>{group({ value: undefined })}</StrictMode>);
    rerender(<StrictMode>{group({ value: 'pro' })}</StrictMode>);
    expect(error, 'each direction is reported once per instance').toHaveBeenCalledTimes(2);
  });

  it('is silent in production and never throws', () => {
    vi.stubEnv('NODE_ENV', 'production');
    const error = spy();
    const { rerender } = render(group({ value: 'pro' }));
    expect(() => rerender(group({ value: undefined }))).not.toThrow();
    expect(error).not.toHaveBeenCalled();
  });
});
