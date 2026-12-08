// provenance: candidate; ttl: 2027-06-30; subject: each navigation wrapper forwards exactly the checked target to its one sink and adds the safety flags (noopener for a new window)
import { describe, expect, it, vi } from 'vitest';
import { navigate, openWindow, pushHistory, replaceHistory, replaceWith } from '../src/navigation.ts';
import { appTarget, linkTarget } from '../src/safeTarget.ts';

describe('navigation wrappers', () => {
  it('navigate and replaceWith call assign and replace with the target and nothing else', () => {
    const nav = { assign: vi.fn(), replace: vi.fn() };
    navigate(appTarget('/accounts/{id}', { id: '7' }), nav);
    replaceWith(linkTarget('/b'), nav);
    expect(nav.assign.mock.calls).toEqual([['/accounts/7']]);
    expect(nav.replace.mock.calls).toEqual([['/b']]);
  });
  it('openWindow opens a new window with noopener and noreferrer', () => {
    const open = vi.spyOn(window, 'open').mockReturnValue(null);
    openWindow(linkTarget('/doc'));
    expect(open).toHaveBeenCalledWith('/doc', '_blank', 'noopener,noreferrer');
    open.mockRestore();
  });
  it('pushHistory and replaceHistory change the history entry without leaving the page', () => {
    pushHistory(linkTarget('/pushed?x=1'));
    expect(window.location.pathname + window.location.search).toBe('/pushed?x=1');
    replaceHistory(linkTarget('/replaced'));
    expect(window.location.pathname).toBe('/replaced');
  });
});
