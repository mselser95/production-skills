import { useId } from 'react';
import type { ComponentPropsWithRef, ReactElement, ReactNode } from 'react';
import { cx } from '../../internal/cx.ts';
import { useUnnamedReport } from '../../internal/name.ts';
import type { Named } from '../../internal/name.ts';
import { isPresent } from '../../internal/present.ts';
import './Link.css';

/**
 * `inline` is a link inside running text: always underlined, because colour alone does not tell it from the text (WCAG 1.4.1).
 * `standalone` is a link that is not inside a sentence (a navigation list, a footer): no underline until hover or keyboard focus (outside forced colours, where it is underlined at rest).
 * There is no variant that removes the underline from an inline link.
 */
export const LINK_VARIANTS = ['inline', 'standalone'] as const;
export type LinkVariant = (typeof LINK_VARIANTS)[number];

/** The props that hand React a markup string to draw instead of children (found by their shape, so the type does not spell a sink). The link draws its own children, and React throws when an element has both. */
type RawMarkupProp = Extract<keyof ComponentPropsWithRef<'a'>, `${string}InnerHTML`>;

type LinkBase<L extends string> = Omit<ComponentPropsWithRef<'a'>, 'children' | RawMarkupProp | 'href' | 'role' | 'target'> &
  Named<L> & {
    /** Where the link goes. Required: an anchor with no `href` is not a link. A `javascript:` URL is refused at run time (see Link). */
    href: string;
    variant?: LinkVariant;
    children?: ReactNode;
    /** Decorative graphic before the text, hidden from assistive technology (the package ships no icon set). */
    leadingIcon?: ReactNode;
    /** Decorative graphic after the text, hidden from assistive technology. */
    trailingIcon?: ReactNode;
  };

/**
 * The window a link opens in. `_blank` is the caller's choice and never a default, and it comes with the words that warn the user
 * (WCAG G201): `newWindowLabel`, appended to the accessible name as visually hidden text, is required by the type exactly when
 * `target` is `_blank`, and refused otherwise. A named browsing context is not offered: it opens a window the same way.
 */
type SameWindow = { target?: '_self' | '_parent' | '_top'; newWindowLabel?: undefined };
type NewWindow = { target: '_blank'; newWindowLabel: string };
export type LinkProps<L extends string = string> = LinkBase<L> & (SameWindow | NewWindow);

/**
 * The URL parser drops leading and trailing C0 controls and spaces, and removes every tab and newline, before it reads the scheme
 * (URL standard, basic URL parser): `  JaVa\nScRiPt:alert(1)` is a `javascript:` URL.
 */
function isScriptUrl(href: string): boolean {
  const cleaned = href.replace(/^[\u0000-\u0020]+/, '').replace(/[\t\n\r]/g, '');
  return /^javascript:/i.test(cleaned);
}

/** The keywords a `target` may be. HTML matches them ASCII case-insensitively after the attribute is read, and any other value names a browsing context. */
const TARGET_KEYWORDS = ['_self', '_parent', '_top', '_blank'] as const;
type TargetKeyword = (typeof TARGET_KEYWORDS)[number];

/** The keyword a `target` stands for after ASCII whitespace is trimmed and ASCII letters are lowercased, or `undefined` for anything else (a named context included). */
function targetKeyword(target: unknown): TargetKeyword | undefined {
  if (typeof target !== 'string') return undefined;
  const text = target.replace(/^[\t\n\f\r ]+|[\t\n\f\r ]+$/g, '').replace(/[A-Z]/g, (letter) => String.fromCharCode(letter.charCodeAt(0) + 32));
  return TARGET_KEYWORDS.find((keyword) => keyword === text);
}

/**
 * Attributes the component owns and checks. A prop in another case (`HREF`, `Target`, `xlinkHref`) is the same attribute to the DOM
 * (the client sets it, the server writes it before or after ours and the parser keeps the first), so a key is compared ignoring ASCII case.
 * The raw-markup prop (any case) is owned too: the link draws its own children, and React throws when an element has both.
 */
const OWNED_ATTRIBUTES = ['href', 'xlink:href', 'xlinkhref', 'target', 'rel', 'role', 'aria-label', 'aria-labelledby', 'dangerouslysetinnerhtml'];

/** What a click or a key press runs. A link whose `href` was refused is not activatable, so these go with it. */
const ACTIVATION_HANDLER = /^on(click|auxclick|dblclick|doubleclick|mousedown|mouseup|pointerdown|pointerup|touchstart|touchend|keydown|keyup|keypress)(capture)?$/i;

/** The caller's other props, without any key that is an owned attribute in another case, and (a refused `href`) without what makes the anchor focusable or clickable. */
function callerProps(rest: object, refused: boolean): ComponentPropsWithRef<'a'> {
  return Object.fromEntries(
    Object.entries(rest).filter(([key]) => {
      const lower = key.toLowerCase();
      return !OWNED_ATTRIBUTES.includes(lower) && !(refused && (lower === 'tabindex' || ACTIVATION_HANDLER.test(key)));
    }),
  );
}

/** The caller's `rel` tokens with `noopener` and `noreferrer` added when they are missing, in the caller's order. */
function mergeRel(rel: string | undefined): string {
  const tokens = (rel ?? '').split(/\s+/).filter((token) => token !== '');
  for (const required of ['noopener', 'noreferrer']) {
    if (!tokens.some((token) => token.toLowerCase() === required)) tokens.push(required);
  }
  return tokens.join(' ');
}

/**
 * A native `<a href>`. It has no role of its own (the anchor with an `href` is the link role) and no disabled state. A caller that
 * wants an action, not a destination, uses `Button`. With `target="_blank"` the component adds `rel="noopener noreferrer"` to the
 * caller's own `rel` and the new-window words to the accessible name. A `javascript:` href is never written: the anchor renders
 * with no `href` at all, which the HTML standard defines as a placeholder (not a link, not focusable, not clickable), and is drawn
 * as plain text. A `_blank` link with no words (a type bypass) opens in the same window, never in a new one without a warning. A
 * `target` is read as a keyword (ASCII whitespace trimmed, case ignored) and anything but `_self`, `_parent`, `_top` or `_blank` is
 * dropped. With no content and no non-blank name (a `string` that is empty at run time) it still renders, and reports once in development.
 */
export function Link<L extends string = string>(props: LinkProps<L>): ReactElement;
export function Link({ variant = 'inline', leadingIcon, trailingIcon, className, href, target, newWindowLabel, rel, children, ref, ...rest }: LinkProps): ReactElement {
  const cueId = useId();
  const safeHref = typeof href === 'string' && !isScriptUrl(href) ? href : undefined;
  const cue = typeof newWindowLabel === 'string' && newWindowLabel.trim() !== '' ? newWindowLabel : undefined;
  const keyword = targetKeyword(target);
  // no text of its own: the icon-only case, which `Named` allows through `aria-label` or `aria-labelledby`
  const iconOnly = !isPresent(children);
  const opensNew = keyword === '_blank' && cue !== undefined;
  // an aria-label or aria-labelledby REPLACES the content as the name, so the hidden words must be part of it too
  const label = rest['aria-label'];
  const labelledby = rest['aria-labelledby'];
  useUnnamedReport('Link', { children, 'aria-label': label, 'aria-labelledby': labelledby });
  return (
    <a
      {...callerProps(rest, safeHref === undefined)}
      ref={ref}
      href={safeHref}
      target={opensNew ? '_blank' : keyword === '_blank' ? undefined : keyword}
      rel={opensNew ? mergeRel(rel) : rel}
      className={cx('ds-link', `ds-link--${variant}`, iconOnly && 'ds-link--icon-only', className)}
      aria-label={opensNew && label !== undefined ? `${label} ${cue}` : label}
      aria-labelledby={opensNew && labelledby !== undefined ? `${labelledby} ${cueId}` : labelledby}
      role={undefined}
    >
      {isPresent(leadingIcon) ? (
        <span className="ds-link__icon ds-link__icon--leading" aria-hidden="true">
          {leadingIcon}
        </span>
      ) : null}
      {children}
      {opensNew ? (
        <span id={cueId} className="ds-link__cue">
          {` ${cue}`}
        </span>
      ) : null}
      {isPresent(trailingIcon) ? (
        <span className="ds-link__icon ds-link__icon--trailing" aria-hidden="true">
          {trailingIcon}
        </span>
      ) : null}
    </a>
  );
}
