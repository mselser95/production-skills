import type { ComponentPropsWithRef } from 'react';
import { Link } from '../../src/index.ts';
import type { LinkProps } from '../../src/index.ts';
import { declareCallbacks } from '../support/rendered.ts';
import type { Overridable, Row } from '../support/rendered.ts';

// An anchor declares no callback of its own; the one a row passes a spy for is the native click.
export const callbacks = declareCallbacks<LinkProps, ComponentPropsWithRef<'a'>>()(['onClick']);

// A caller may override none of the attributes the component owns (the role is dropped, the new-window words are part of the name).
export const overridable: Overridable = {};

// The box of an inline link is 4 px taller than its text above and below (that is what makes it a 24 px target), so the text around it needs
// the relaxed line height of the theme for the extra to stay inside its paragraph. The gallery's target-size check has no exception for a link
// inside a sentence, so every row below meets the size by itself.
const ROOMY = { lineHeight: 'var(--ds-line-height-relaxed)' };
const ICON = <svg aria-hidden="true" focusable="false" width="16" height="16" />;
const LONG = 'https://example.com/an/address/that/has/no/space/in/it/and/keeps/going/until/the/container/ends';

export const rows: readonly Row[] = [
  {
    component: 'Link',
    state: 'inline in a paragraph, underlined, with a click callback',
    render: (spy) => (
      <p style={ROOMY}>
        By continuing you accept the <Link href="#terms" onClick={spy('onClick')}>terms of service</Link> and the privacy notice.
      </p>
    ),
  },
  { component: 'Link', state: 'standalone, no underline until hover or focus outside forced colours', render: () => <Link href="#pricing" variant="standalone">Pricing</Link> },
  {
    component: 'Link',
    state: 'standalone in a list',
    render: () => (
      <ul>
        <li><Link href="#docs" variant="standalone">Documentation</Link></li>
        <li><Link href="#status" variant="standalone">Status</Link></li>
        <li><Link href="#contact" variant="standalone">Contact us</Link></li>
      </ul>
    ),
  },
  {
    component: 'Link',
    state: 'opens a new window, with its words and a rel of the caller',
    render: () => (
      <p style={ROOMY}>
        Read the <Link href="https://example.com/guide" target="_blank" rel="author" newWindowLabel="(opens in a new window)">full guide</Link> before you start.
      </p>
    ),
  },
  { component: 'Link', state: 'standalone, leading and trailing icons', render: () => <Link href="#export" variant="standalone" leadingIcon={ICON} trailingIcon={ICON}>Export report</Link> },
  { component: 'Link', state: 'icon only, named by aria-label', render: () => <Link href="#home" variant="standalone" aria-label="Home" leadingIcon={ICON} /> },
  {
    component: 'Link',
    state: 'icon only, opens a new window, named by aria-label',
    render: () => <Link href="https://example.com" variant="standalone" aria-label="Example site" target="_blank" newWindowLabel="(opens in a new window)" leadingIcon={ICON} />,
  },
  {
    component: 'Link',
    state: 'a long unbroken label, inline, in a narrow container',
    render: () => (
      <div style={{ ...ROOMY, inlineSize: '10rem' }}>
        <Link href="#long">{LONG}</Link>
      </div>
    ),
  },
  {
    component: 'Link',
    state: 'a long unbroken label, standalone, in a narrow container',
    render: () => (
      <div style={{ inlineSize: '10rem' }}>
        <Link href="#long" variant="standalone">{LONG}</Link>
      </div>
    ),
  },
  {
    component: 'Link',
    state: 'right-to-left text with a leading icon and a new window',
    render: () => (
      <p dir="rtl" style={ROOMY}>
        اقرأ <Link href="https://example.com/ar" target="_blank" newWindowLabel="(يفتح في نافذة جديدة)" leadingIcon={ICON}>الدليل الكامل</Link> قبل أن تبدأ.
      </p>
    ),
  },
  {
    component: 'Link',
    state: 'a javascript: URL is refused: plain text, no link',
    render: () => (
      <p style={ROOMY}>
        Nothing to click: <Link href="javascript:void(0)">this address</Link>.
      </p>
    ),
  },
];
