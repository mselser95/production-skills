import type { ComponentPropsWithRef, ReactNode } from 'react';
import { cx } from '../../internal/cx.ts';
import { isPresent } from '../../internal/present.ts';
import './EmptyState.css';

/** Heading levels `<h1>` to `<h6>`. The level depends on where the empty state sits in the page, so there is no default. */
export const EMPTY_STATE_HEADING_LEVELS = [1, 2, 3, 4, 5, 6] as const;
export type EmptyStateHeadingLevel = (typeof EMPTY_STATE_HEADING_LEVELS)[number];

const HEADINGS = { 1: 'h1', 2: 'h2', 3: 'h3', 4: 'h4', 5: 'h5', 6: 'h6' } as const;

/** The element of a heading. A level outside 1 to 6, or none (a cast gets past the types), falls back to a `<p>`: the text stays and no wrong level enters the page's outline. */
function headingElement(level: unknown): 'h1' | 'h2' | 'h3' | 'h4' | 'h5' | 'h6' | 'p' {
  const known = EMPTY_STATE_HEADING_LEVELS.find((l) => l === level);
  return known === undefined ? 'p' : HEADINGS[known];
}

/** Owned by the component, written after the rest props: a static region has no role of its own, so a caller's value cannot win. */
const OWNED = { role: undefined, 'aria-label': undefined } as const;

export type EmptyStateProps = Omit<ComponentPropsWithRef<'div'>, 'role' | 'aria-label'> & {
  /** What is missing, as the heading text. */
  heading: ReactNode;
  /** The level of the heading, from where the empty state sits in the page. Required: there is no default. */
  headingLevel: EmptyStateHeadingLevel;
  /** One or two sentences on why it is empty and what to do. */
  description?: ReactNode;
  /** A decorative picture. It is hidden from assistive technology (`aria-hidden`), so it must carry no meaning the text lacks. */
  icon?: ReactNode;
  /** `children` is the action slot: a Button or Link the caller creates. The component does not make one. */
};

/**
 * What a list or page shows when there is nothing yet. A static `<div>` with NO role: it is read in page order, and the heading
 * (`<h1>`..`<h6>` as the caller says) already puts it in the outline, so a landmark would only add noise. The icon is decorative
 * (`aria-hidden`). `children` is the action, passed in by the caller. A heading with an invalid level (only through a cast)
 * renders as a `<p>`, never throws and never drops the text.
 */
export function EmptyState({ heading, headingLevel, description, icon, className, children, ref, ...rest }: EmptyStateProps) {
  const Heading = headingElement(headingLevel);
  return (
    <div {...rest} {...OWNED} ref={ref} className={cx('ds-empty-state', className)}>
      {isPresent(icon) ? (
        <span className="ds-empty-state__icon" aria-hidden="true">
          {icon}
        </span>
      ) : null}
      <Heading className="ds-empty-state__heading">{heading}</Heading>
      {isPresent(description) ? <p className="ds-empty-state__description">{description}</p> : null}
      {isPresent(children) ? <div className="ds-empty-state__action">{children}</div> : null}
    </div>
  );
}
