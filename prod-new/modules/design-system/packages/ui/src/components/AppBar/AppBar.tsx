import type { ComponentPropsWithRef, ReactNode } from 'react';
import { cx } from '../../internal/cx.ts';
import { isPresent } from '../../internal/present.ts';
import './AppBar.css';

/** Heading levels `<h1>` to `<h6>` for the optional title. */
export const APP_BAR_HEADING_LEVELS = [1, 2, 3, 4, 5, 6] as const;
export type AppBarHeadingLevel = (typeof APP_BAR_HEADING_LEVELS)[number];

/** How the bar sits in the page: in the flow, or stuck to the start of its scroll container. */
export const APP_BAR_POSITIONS = ['static', 'sticky'] as const;
export type AppBarPosition = (typeof APP_BAR_POSITIONS)[number];

/** Owned by the component, written after the rest props so a caller's value cannot win. */
const OWNED = { role: undefined } as const;

const HEADINGS = { 1: 'h1', 2: 'h2', 3: 'h3', 4: 'h4', 5: 'h5', 6: 'h6' } as const;

/** The element of the title. A level outside 1 to 6, or none, falls back to a `<p>`: the text stays and no wrong level enters the outline. */
function titleElement(level: unknown): 'h1' | 'h2' | 'h3' | 'h4' | 'h5' | 'h6' | 'p' {
  const known = APP_BAR_HEADING_LEVELS.find((l) => l === level);
  return known === undefined ? 'p' : HEADINGS[known];
}

type AppBarBase = Omit<ComponentPropsWithRef<'header'>, 'role'> & {
  /** Brand or title block, first in the bar. */
  start?: ReactNode;
  /** Actions, last in the bar. */
  end?: ReactNode;
  /** Default `static`; any other value is treated as `static`. */
  position?: AppBarPosition;
};

/** A heading and its level come together or not at all: `headingLevel` is required when `heading` is given. The native `title` attribute stays a string. */
export type AppBarProps = AppBarBase & ({ heading?: undefined; headingLevel?: undefined } | { heading: ReactNode; headingLevel: AppBarHeadingLevel });

/**
 * The application's top bar: a native `<header>`, which is the banner landmark unless it sits inside article, aside, main, nav or
 * section. Order: `start`, `heading`, children (the middle), `end`. The component owns `role` (not a prop; a value passed through a
 * cast is dropped). A heading with an invalid level (only through a cast) renders a `<p>`. `position="sticky"` adds a class, `data-position` and a token z-index in the CSS; the document order is unchanged.
 */
export function AppBar({ start, end, heading, headingLevel, position, className, children, ...rest }: AppBarProps) {
  const sticky = position === 'sticky';
  const Title = titleElement(headingLevel);
  return (
    <header {...rest} {...OWNED} className={cx('ds-app-bar', sticky && 'ds-app-bar--sticky', className)} data-position={sticky ? 'sticky' : 'static'}>
      {isPresent(start) && <div className="ds-app-bar__start">{start}</div>}
      {isPresent(heading) && <Title className="ds-app-bar__title">{heading}</Title>}
      <div className="ds-app-bar__middle">{children}</div>
      {isPresent(end) && <div className="ds-app-bar__end">{end}</div>}
    </header>
  );
}
