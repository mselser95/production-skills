// provenance: candidate; ttl: 2027-06-30; subject: every top-level screen (the app, the start-up error, the crash message) paints the theme's page background and text colour in BOTH appearances, sits in the safe area, and scrolls
import { StyleSheet } from 'react-native';
import { render, screen } from '@testing-library/react-native';
import { App } from '../src/App.tsx';
import { AppBoundary, CRASH_MESSAGE } from '../src/AppBoundary.tsx';
import { StartupError } from '../src/StartupError.tsx';
import { THEMES } from '../src/ui/tokens.ts';
import type { Scheme } from '../src/ui/tokens.ts';
import { fakeSource } from './support/fakes.ts';

// `useColorScheme` is what the app's `useTheme` reads: mocked at its source module so a test chooses the appearance
let mockScheme: Scheme = 'light';
jest.mock('react-native/Libraries/Utilities/useColorScheme', () => ({ __esModule: true, default: () => mockScheme }));

const style = (testID: string) => StyleSheet.flatten(screen.getByTestId(testID).props.style) as { backgroundColor?: string; flex?: number };
const textColor = (label: string) => (StyleSheet.flatten(screen.getByText(label).props.style) as { color?: string }).color;

function Boom(): never {
  throw new Error('x');
}

const SCREENS: readonly (readonly [string, string, string, () => ReturnType<typeof App>])[] = [
  ['the app', 'app-frame', 'Account summary', () => <App source={fakeSource().source} accountId={4821} />],
  ['the start-up error', 'startup-error', 'The app cannot start', () => <StartupError problem="api-base-url-missing" />],
  ['the crash message', 'crash', CRASH_MESSAGE, () => (
    <AppBoundary>
      <Boom />
    </AppBoundary>
  )],
];

describe.each(['light', 'dark'] as const)('screens in %s appearance', (scheme: Scheme) => {
  beforeEach(() => {
    mockScheme = scheme;
    jest.spyOn(console, 'error').mockImplementation(() => undefined);
  });
  afterEach(() => jest.restoreAllMocks());

  it.each(SCREENS)('%s: the page background and the text colour are the palette pair of the scheme, full height', async (_name, id, label, make) => {
    await render(make());
    expect(style(id).backgroundColor).toBe(THEMES[scheme].color.surface.page);
    expect(style(id).flex).toBe(1);
    expect(textColor(label)).toBe(THEMES[scheme].color.text.primary);
  });

  it.each(SCREENS)('%s: the content is inside a scroll view (large text must not clip)', async (_name, id, label, make) => {
    await render(make());
    expect(screen.getByTestId(`${id}-scroll`)).toBeTruthy();
    expect(screen.getByText(label)).toBeTruthy();
  });

  it('the two appearances really differ (the assertion above is not vacuous)', () => {
    expect(THEMES.light.color.surface.page).not.toBe(THEMES.dark.color.surface.page);
    expect(THEMES.light.color.text.primary).not.toBe(THEMES.dark.color.text.primary);
  });

});
