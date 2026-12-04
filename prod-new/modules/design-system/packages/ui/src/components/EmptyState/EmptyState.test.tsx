// provenance: candidate; ttl: 2027-06-30; subject: EmptyState is a static, role-less div with a heading at the level the caller gives, an optional description, a decorative aria-hidden icon and an action slot passed as children
import { render, screen } from '@testing-library/react';
import { createRef } from 'react';
import { describe, expect, it, vi } from 'vitest';
import { EMPTY_STATE_HEADING_LEVELS, EmptyState } from './EmptyState.tsx';

describe('EmptyState structure', () => {
  it('is a plain <div> with no role, holding the heading, description and action in order', () => {
    const { container } = render(
      <EmptyState heading="No projects" headingLevel={2} description="Create one to get started.">
        <button type="button">New project</button>
      </EmptyState>,
    );
    const root = container.firstElementChild;
    expect(root?.tagName).toBe('DIV');
    expect(root?.hasAttribute('role')).toBe(false);
    expect(root?.hasAttribute('aria-label')).toBe(false);
    expect(screen.queryByRole('region')).toBeNull();
    expect(screen.queryByRole('status')).toBeNull();
    const heading = screen.getByRole('heading', { name: 'No projects', level: 2 });
    const text = screen.getByText('Create one to get started.');
    const action = screen.getByRole('button', { name: 'New project' });
    expect(root?.contains(heading) && root.contains(text) && root.contains(action)).toBe(true);
    expect(heading.compareDocumentPosition(text) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
    expect(text.compareDocumentPosition(action) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
  });

  it('writes the level the caller gives, for every level', () => {
    for (const level of EMPTY_STATE_HEADING_LEVELS) {
      const { unmount } = render(<EmptyState heading="Nothing" headingLevel={level} />);
      expect(screen.getByRole('heading', { name: 'Nothing', level }).tagName).toBe(`H${String(level)}`);
      unmount();
    }
  });

  it('renders no description and no action wrapper when none is given', () => {
    const { container } = render(<EmptyState heading="Nothing" headingLevel={3} description="" />);
    expect(container.querySelector('.ds-empty-state__description')).toBeNull();
    expect(container.querySelector('.ds-empty-state__action')).toBeNull();
    expect(container.querySelector('.ds-empty-state__icon')).toBeNull();
  });

  it('the action is the caller\'s own element, not one made here', () => {
    render(
      <EmptyState heading="Nothing" headingLevel={2}>
        <a href="/docs">Read the docs</a>
      </EmptyState>,
    );
    expect(screen.getByRole('link', { name: 'Read the docs' }).getAttribute('href')).toBe('/docs');
    expect(screen.queryByRole('button')).toBeNull();
  });
});

describe('EmptyState icon', () => {
  it('is decorative: wrapped in aria-hidden, so it is not in the accessibility tree', () => {
    const { container } = render(<EmptyState heading="Nothing" headingLevel={2} icon={<svg data-probe="icon" />} />);
    const wrapper = container.querySelector('.ds-empty-state__icon');
    expect(wrapper?.getAttribute('aria-hidden')).toBe('true');
    expect(wrapper?.querySelector('[data-probe="icon"]')).not.toBeNull();
    expect(screen.queryByRole('img')).toBeNull();
  });
});

describe('EmptyState root, ref, class and attributes', () => {
  it('forwards ref to the root div (object and callback)', () => {
    const objectRef = createRef<HTMLDivElement>();
    const callback = vi.fn();
    const { container } = render(
      <>
        <EmptyState ref={objectRef} heading="A" headingLevel={2} />
        <EmptyState ref={callback} heading="B" headingLevel={2} />
      </>,
    );
    expect(objectRef.current).toBe(container.firstElementChild);
    expect(callback).toHaveBeenCalledTimes(1);
  });

  it('appends a caller class after ds-empty-state and passes native attributes', () => {
    const { container } = render(<EmptyState className="extra" id="e1" data-probe="yes" heading="A" headingLevel={2} />);
    const root = container.firstElementChild;
    expect(root?.className).toBe('ds-empty-state extra');
    expect(root?.getAttribute('id')).toBe('e1');
    expect(root?.getAttribute('data-probe')).toBe('yes');
  });

  it('owns role: a value passed through a cast is dropped', () => {
    const stray: Record<string, string> = { role: 'alert', 'aria-label': 'Other' };
    const { container } = render(<EmptyState {...stray} heading="A" headingLevel={2} />);
    expect(container.firstElementChild?.hasAttribute('role')).toBe(false);
    expect(container.firstElementChild?.hasAttribute('aria-label')).toBe(false);
  });

  it('writes no inline style', () => {
    render(<EmptyState heading="A" headingLevel={2} icon="x" description="d" />);
    expect(document.querySelectorAll('[style]')).toHaveLength(0);
  });
});

describe('EmptyState heading at run time (values the types refuse)', () => {
  // `object` is spread after the typed props, so the call compiles and the run-time value wins: what a cast or an untyped caller does.
  const loose = (props: object) => <EmptyState heading="Nothing" headingLevel={2} {...props} />;

  it('a level outside 1 to 6, or none, renders the heading as a <p>: the text stays, nothing throws', () => {
    for (const level of [0, 7, 2.5, -1, Number.NaN, '2', null, undefined]) {
      const { unmount } = render(loose({ heading: 'Nothing', headingLevel: level }));
      expect(screen.queryByRole('heading'), `level ${String(level)}`).toBeNull();
      expect(screen.getByText('Nothing').tagName).toBe('P');
      unmount();
    }
  });
});
