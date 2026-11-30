import type { ComponentPropsWithRef } from 'react';
import { Link } from '../../src/index.ts';
import type { LinkProps } from '../../src/index.ts';
import { declareCallbacks } from '../support/rendered.ts';
import type { Overridable, Row } from '../support/rendered.ts';

// An anchor declares no callback of its own; the one a row passes a spy for is the native click.
export const callbacks = declareCallbacks<LinkProps, ComponentPropsWithRef<'a'>>()(['onClick']);

// A caller may override none of the attributes the component owns (the role is dropped, the new-window words are part of the name).
export const overridable: Overridable = {};

// An inline link has no box of its own beyond its text: it relies on the "Inline" exception of the target size criterion (WCAG 2.2 SC 2.5.8),
// so every row below puts it inside a sentence. A standalone link and an icon-only link (in either variant) are not exempt and are 24 by 24 by
// themselves. No row sets a line height: the text around a link keeps the theme's.
const ICON = <svg aria-hidden="true" focusable="false" width="16" height="16" />;
const LONG = 'https://example.com/an/address/that/has/no/space/in/it/and/keeps/going/until/the/container/ends';

export const rows: readonly Row[] = [
  {
    component: 'Link',
    state: 'inline in a paragraph, underlined, with a click callback',
    render: (spy) => (
      <p>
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
      <p>
        Read the <Link href="https://example.com/guide" target="_blank" rel="author" newWindowLabel="(opens in a new window)">full guide</Link> before you start.
      </p>
    ),
  },
  { component: 'Link', state: 'standalone, leading and trailing icons', render: () => <Link href="#export" variant="standalone" leadingIcon={ICON} trailingIcon={ICON}>Export report</Link> },
  { component: 'Link', state: 'icon only, named by aria-label', render: () => <Link href="#home" variant="standalone" aria-label="Home" leadingIcon={ICON} /> },
  {
    component: 'Link',
    state: 'icon only, inline in a sentence, 24 by 24 by itself',
    render: () => (
      <p>
        Back to the <Link href="#home" aria-label="Home" leadingIcon={ICON} /> page.
      </p>
    ),
  },
  {
    component: 'Link',
    state: 'icon only, opens a new window, named by aria-label',
    render: () => <Link href="https://example.com" variant="standalone" aria-label="Example site" target="_blank" newWindowLabel="(opens in a new window)" leadingIcon={ICON} />,
  },
  {
    component: 'Link',
    state: 'a long unbroken label, inline, in a narrow container',
    render: () => (
      <div style={{ inlineSize: '10rem' }}>
        See <Link href="#long">{LONG}</Link>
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
      <p dir="rtl">
        اقرأ <Link href="https://example.com/ar" target="_blank" newWindowLabel="(يفتح في نافذة جديدة)" leadingIcon={ICON}>الدليل الكامل</Link> قبل أن تبدأ.
      </p>
    ),
  },
  {
    component: 'Link',
    state: 'a javascript: URL is refused: plain text, no link',
    render: () => (
      <p>
        Nothing to click: <Link href="javascript:void(0)">this address</Link>.
      </p>
    ),
  },
];
