import { useId } from 'react';
import type { ComponentPropsWithRef, ReactNode, Ref } from 'react';
import { cx } from '../../internal/cx.ts';
import { useMergedRef } from '../../internal/mergeRefs.ts';
import { isPresent } from '../../internal/present.ts';
import './Card.css';

/** Heading levels `<h1>` to `<h6>`. The level depends on where the card sits in the page, so there is no default. */
export const CARD_HEADING_LEVELS = [1, 2, 3, 4, 5, 6] as const;
export type CardHeadingLevel = (typeof CARD_HEADING_LEVELS)[number];

/** Owned by the component, written after the rest props so a caller's value cannot win. */
const OWNED = { role: undefined, 'aria-label': undefined } as const;

const HEADINGS = { 1: 'h1', 2: 'h2', 3: 'h3', 4: 'h4', 5: 'h5', 6: 'h6' } as const;

/** The element of a heading. A level outside 1 to 6, or none (a cast gets past the types), falls back to a `<p>`: the text stays and still names the card, and no wrong level enters the page's outline. */
function headingElement(level: unknown): 'h1' | 'h2' | 'h3' | 'h4' | 'h5' | 'h6' | 'p' {
  const known = CARD_HEADING_LEVELS.find((l) => l === level);
  return known === undefined ? 'p' : HEADINGS[known];
}

type CardBase = Omit<ComponentPropsWithRef<'article'>, 'ref' | 'role' | 'aria-label' | 'aria-labelledby'> & {
  /** The root is an `<article>` or a `<div>`: the ref is typed for the common base. */
  ref?: Ref<HTMLElement>;
};

/** A heading and its level come together or not at all: `headingLevel` is required when `heading` is given. */
export type CardProps = CardBase & ({ heading?: undefined; headingLevel?: undefined } | { heading: ReactNode; headingLevel: CardHeadingLevel });

/**
 * A content container. With a heading it is an `<article>` named by that heading (`aria-labelledby` points at the heading's own
 * generated id) and the heading is `<h1>`..`<h6>` as the caller says. Without one it is a plain `<div>` with no role. The
 * component owns `role`, `aria-label` and `aria-labelledby` (not props). A heading with an invalid or missing level (only through a
 * cast) renders as a `<p>`, never throws and never drops the text.
 */
export function Card({ heading, headingLevel, className, children, ref, ...rest }: CardProps) {
  const headingId = useId();
  const merged = useMergedRef<HTMLElement | null>(undefined, ref);
  const classes = cx('ds-card', className);
  if (isPresent(heading)) {
    const Heading = headingElement(headingLevel);
    return (
      <article {...rest} {...OWNED} ref={merged} className={classes} aria-labelledby={headingId}>
        <Heading id={headingId} className="ds-card__heading">
          {heading}
        </Heading>
        <div className="ds-card__body">{children}</div>
      </article>
    );
  }
  return (
    <div {...rest} {...OWNED} ref={merged} className={classes} aria-labelledby={undefined}>
      {children}
    </div>
  );
}
