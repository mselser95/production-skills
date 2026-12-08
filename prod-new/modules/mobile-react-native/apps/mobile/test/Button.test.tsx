// provenance: candidate; ttl: 2027-06-30; subject: the Button keeps the design-system Button contract on a device (variants, sizes, loading and disabled state, accessibility state that the component owns)
import { fireEvent, render, screen } from '@testing-library/react-native';
import { Text } from 'react-native';
import { BUTTON_SIZES, BUTTON_VARIANTS, Button, buttonStyle, buttonTextColor } from '../src/ui/Button.tsx';
import { THEMES, touchSlop } from '../src/ui/tokens.ts';

const T = THEMES.light;

describe('Button: look (every value is a token)', () => {
  it('has the same variants and sizes as the web Button', () => {
    expect([...BUTTON_VARIANTS]).toEqual(['primary', 'secondary', 'destructive']);
    expect([...BUTTON_SIZES]).toEqual(['sm', 'md', 'lg', 'xl']);
  });

  it.each(BUTTON_VARIANTS.flatMap((v) => BUTTON_SIZES.map((s) => [v, s] as const)))('%s %s: colours, height and padding come from the theme', (variant, size) => {
    const idle = buttonStyle(T, variant, size, { pressed: false, disabled: false });
    const pressed = buttonStyle(T, variant, size, { pressed: true, disabled: false });
    expect(idle.backgroundColor).toBe(T.color.action[variant].default);
    expect(pressed.backgroundColor).toBe(T.color.action[variant].pressed);
    expect(idle.minHeight).toBe(T.controlHeight[size]);
    expect(idle.borderRadius).toBe(T.radius.md);
    expect(idle.borderColor).toBe(variant === 'secondary' ? T.color.border.default : T.color.action[variant].default);
  });

  it('disabled uses the disabled surface and border, and a disabled label colour', () => {
    const s = buttonStyle(T, 'primary', 'md', { pressed: false, disabled: true });
    expect(s.backgroundColor).toBe(T.color.surface.disabled);
    expect(s.borderColor).toBe(T.color.border.disabled);
    expect(buttonTextColor(T, 'primary', true)).toBe(T.color.text.disabled);
    expect(buttonTextColor(T, 'secondary', false)).toBe(T.color.text.primary);
    expect(buttonTextColor(T, 'destructive', false)).toBe(T.color.text.onAction);
  });

  it('the dark theme paints the same variant with other colours', () => {
    expect(buttonStyle(THEMES.dark, 'primary', 'md', { pressed: false, disabled: false }).backgroundColor).not.toBe(T.color.action.primary.default);
  });

  it('every size has a touch target of at least the large control height (hit slop fills the difference)', () => {
    for (const size of BUTTON_SIZES) {
      const slop = touchSlop(T, size);
      expect(T.controlHeight[size] + slop.top + slop.bottom).toBeGreaterThanOrEqual(T.controlHeight.lg);
    }
  });
});

describe('Button: behaviour and accessibility state', () => {
  it('is a button named by its label, calls onPress once, and is neither busy nor disabled', async () => {
    const onPress = jest.fn();
    await render(<Button onPress={onPress}>Save</Button>);
    const b = screen.getByRole('button', { name: 'Save' });
    await fireEvent.press(b);
    expect(onPress).toHaveBeenCalledTimes(1);
    expect(b).not.toBeBusy();
    expect(b).toBeEnabled();
  });

  it('loading: busy and disabled for assistive technology, onPress is NOT called, and it is still a focusable (not system-disabled) element', async () => {
    const onPress = jest.fn();
    await render(
      <Button loading onPress={onPress}>
        Save
      </Button>,
    );
    const b = screen.getByRole('button', { name: 'Save' });
    expect(b).toBeBusy();
    expect(b).toBeDisabled();
    await fireEvent.press(b);
    expect(onPress).not.toHaveBeenCalled();
    expect(b.props.focusable).not.toBe(false);
  });

  it('while loading the component wins over the caller: aria-busy, aria-disabled, accessibilityState and disabled all say idle, the button still says busy and disabled', async () => {
    const callerSaysIdle = { 'aria-busy': false, 'aria-disabled': false, accessibilityState: { busy: false, disabled: false }, disabled: false };
    await render(
      <Button loading {...callerSaysIdle}>
        Save
      </Button>,
    );
    const b = screen.getByRole('button', { name: 'Save' });
    expect(b).toBeBusy();
    expect(b).toBeDisabled();
  });

  it('not loading, the caller cannot make the button busy from outside either', async () => {
    await render(<Button {...{ 'aria-busy': true, accessibilityState: { busy: true } }}>Save</Button>);
    expect(screen.getByRole('button', { name: 'Save' })).not.toBeBusy();
  });

  it('disabled: announced as disabled, not busy, onPress is not called', async () => {
    const onPress = jest.fn();
    await render(
      <Button disabled onPress={onPress}>
        Save
      </Button>,
    );
    const b = screen.getByRole('button', { name: 'Save' });
    expect(b).toBeDisabled();
    expect(b).not.toBeBusy();
    await fireEvent.press(b);
    expect(onPress).not.toHaveBeenCalled();
  });

  it('passes testID and accessibilityLabel through', async () => {
    await render(
      <Button testID="x" accessibilityLabel="Save the form">
        Save
      </Button>,
    );
    expect(screen.getByTestId('x')).toBeTruthy();
    expect(screen.getByRole('button', { name: 'Save the form' })).toBeTruthy();
  });

  it('empty content renders no label', async () => {
    await render(
      <Button testID="x">{''}</Button>,
    );
    expect(screen.queryByText(/./)).toBeNull();
  });
});

describe('Button: spinner placement (the web rule, three cases)', () => {
  const icon = <Text>i</Text>;
  it('a label alone: the spinner sits beside it only while loading', async () => {
    const { rerender } = await render(<Button>Go</Button>);
    expect(screen.queryByTestId('button-spinner', { includeHiddenElements: true })).toBeNull();
    await rerender(<Button loading>Go</Button>);
    expect(screen.getAllByTestId('button-spinner', { includeHiddenElements: true })).toHaveLength(1);
  });
  it('with a leading icon: the spinner replaces the icon slot (one spinner, the icon stays in the tree, hidden)', async () => {
    await render(
      <Button loading leadingIcon={icon}>
        Go
      </Button>,
    );
    expect(screen.getAllByTestId('button-spinner', { includeHiddenElements: true })).toHaveLength(1);
    expect(screen.getByText('i', { includeHiddenElements: true })).toBeTruthy();
  });
  it('an icon-only trailing button: the spinner replaces the trailing icon', async () => {
    await render(<Button loading trailingIcon={icon} accessibilityLabel="More" />);
    expect(screen.getAllByTestId('button-spinner', { includeHiddenElements: true })).toHaveLength(1);
  });
  it('icons are decorative: hidden from assistive technology, the name is the label', async () => {
    await render(
      <Button leadingIcon={icon} trailingIcon={icon}>
        Go
      </Button>,
    );
    expect(screen.getByRole('button', { name: 'Go' })).toBeTruthy();
    expect(screen.queryAllByText('i')).toHaveLength(0);
    expect(screen.getAllByText('i', { includeHiddenElements: true })).toHaveLength(2);
  });
});
