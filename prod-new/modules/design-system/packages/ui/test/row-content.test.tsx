// provenance: candidate; ttl: 2027-06-30; subject: a caller's marked content in a container row may be built from the pinned content components (Button) and from no other component; a ring on a child element of the component's own class is reported with the way out
import { render } from '@testing-library/react';
import type { ReactNode } from 'react';
import { describe, expect, it } from 'vitest';
import { Button } from '../src/index.ts';
import { FOREIGN_RING_MESSAGE, foreignFocusRings } from './css.ts';
import { rows as cardRows } from './rows/Card.rows.tsx';
import { CONTAINER_COMPONENTS, CONTENT_COMPONENTS, rendersInteractive, rowMarkerFindings, spyBag } from './support/rendered.ts';
import type { Row } from './support/rendered.ts';

const at = (component: string, render: Row['render']): Row => ({ component, state: 'probe', render });
const Card = ({ children }: { children?: ReactNode }) => <article>{children}</article>;
const Ghost = () => <button type="button">Go</button>;

describe("a container row's marked content", () => {
  it('the content components are pinned: Button only, a container is not one', () => {
    expect([...CONTENT_COMPONENTS]).toEqual(['Button']);
    expect(CONTENT_COMPONENTS.filter((c) => CONTAINER_COMPONENTS.includes(c))).toEqual([]);
  });

  it("the Card rows' caller control is the package's own Button inside a marked host element, with no marker finding, and the card still reads as not interactive", () => {
    const row = cardRows.find((r) => r.state === 'a control inside, with a caller class');
    expect(row).toBeDefined();
    if (row === undefined) return;
    expect(rowMarkerFindings([row])).toEqual([]);
    const view = render(row.render(spyBag().factory));
    expect(view.container.querySelector('[data-row-content] > button.ds-button.extra'), "the caller's control is the package's own Button, carrying the caller's class").not.toBeNull();
    view.unmount();
    expect(rendersInteractive(cardRows)).toBe(false);
  });

  it('a pinned content component inside a marked element passes; any other component inside it is a finding', () => {
    expect(rowMarkerFindings([at('Card', () => <Card><div data-row-content=""><Button>x</Button></div></Card>)])).toEqual([]);
    expect(rowMarkerFindings([at('Card', () => <Card><div data-row-content=""><Ghost /></div></Card>)]).join('\n')).toContain('a component (<Ghost>) inside a data-row-content element');
  });

  it('the marker on the Button itself (a prop of a component) stays refused: it would hide the component\'s own element', () => {
    expect(rowMarkerFindings([at('Card', () => <Card><Button data-row-content="">x</Button></Card>)]).join('\n')).toContain('passed as a prop to <Button>');
  });
});

describe('the focus-ring finding on a child element', () => {
  const ring = 'outline: var(--ds-border-width-medium) solid var(--ds-color-border-focus);';

  it('a ring on a child of the component\'s own class is reported, and the message gives the way out', () => {
    expect(foreignFocusRings(`.ds-menu a:focus-visible { ${ring} }`, ['ds-menu'])).toEqual(['.ds-menu a:focus-visible']);
    expect(foreignFocusRings(`.ds-menu__link:focus-visible { ${ring} }`, ['ds-menu'])).toEqual([]);
    expect(FOREIGN_RING_MESSAGE).toContain('child element');
    expect(FOREIGN_RING_MESSAGE).toContain('.ds-menu a:focus-visible');
    expect(FOREIGN_RING_MESSAGE).toContain('put a class on that element');
  });
});
