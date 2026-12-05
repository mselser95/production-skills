import { readdirSync, readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { renderToStaticMarkup } from 'react-dom/server';
import { describe, expect, it } from 'vitest';
import { DocsRoute } from '../src/docs/Layout.tsx';
import { PATTERN_PAGES } from '../src/docs/patterns/index.ts';

const FOLDER = join(dirname(fileURLToPath(import.meta.url)), '..', 'src', 'docs', 'patterns');
const html = (slug: string): string => renderToStaticMarkup(<DocsRoute pages={PATTERN_PAGES} section="patterns" slug={slug} />);
const attr = (tag: string, name: string): string | undefined => new RegExp(`\\s${name}="([^"]*)"`).exec(tag)?.[1];
const text = (s: string): string => s.replace(/<span[^>]*aria-hidden="true"[^>]*>[^<]*<\/span>/g, '').replace(/<[^>]*>/g, '').replaceAll('&#x27;', "'").replaceAll('&amp;', '&');
const tags = (h: string, name: string): string[] => [...h.matchAll(new RegExp(`<${name}(?=[\\s>])[^>]*>`, 'g'))].map((m) => m[0]);
const byId = (h: string, id: string): string => new RegExp(`<([a-z0-9]+)\\s(?:[^>]*\\s)?id="${id}"[^>]*>([\\s\\S]*?)</\\1>`).exec(h)?.[2] ?? '';

/** The accessible name of a native control: its `<label for>`, an enclosing label, `aria-label`, or the legend of its group. */
function nameOf(h: string, tag: string): string {
  const label = attr(tag, 'aria-label');
  if (label !== undefined) return label;
  const id = attr(tag, 'id');
  if (id !== undefined) {
    const m = new RegExp(`<label\\s[^>]*for="${id}"[^>]*>([\\s\\S]*?)</label>`).exec(h);
    if (m?.[1] !== undefined) return text(m[1]);
  }
  const at = h.indexOf(tag);
  const open = h.lastIndexOf('<label', at);
  const close = h.indexOf('</label>', at);
  if (open >= 0 && close > at && !h.slice(open, at).includes('</label>')) return text(h.slice(open, close));
  return '';
}

const controls = (h: string): string[] => [...h.matchAll(/<(?:input|select|textarea)(?=[\s>])[^>]*>/g)].map((m) => m[0]).filter((t) => attr(t, 'type') !== 'hidden');

describe('the pattern pages', () => {
  it('lists exactly the three pages, in the patterns section', () => {
    expect(PATTERN_PAGES.map((p) => [p.section, p.slug, p.title])).toEqual([
      ['patterns', 'form', 'Form'],
      ['patterns', 'data-list', 'DataList'],
      ['patterns', 'app-shell', 'AppShell'],
    ]);
  });

  it('renders every page inside the shell, with its own h1 title', () => {
    for (const p of PATTERN_PAGES) {
      const h = html(p.slug);
      expect(h.match(/<h1[\s>][^]*?<\/h1>/g)).toEqual([`<h1>${p.title}</h1>`]);
    }
  });

  it('has exactly one main landmark per page, the shell\'s, and no second banner-less main', () => {
    for (const p of PATTERN_PAGES) {
      const h = html(p.slug);
      expect(h.match(/<main[\s>]/g)).toHaveLength(1);
      expect(h.includes('role="main"')).toBe(false);
    }
  });
});

describe('Form', () => {
  const h = html('form');
  it('names every control, with exact names', () => {
    const named = controls(h).map((t) => [attr(t, 'type') ?? t.slice(1, 7), nameOf(h, t)]);
    expect(named).toEqual([
      ['text', 'Full name'],
      ['email', 'Email'],
      ['select', 'Role'],
      ['radio', 'Free'],
      ['radio', 'Team'],
      ['checkbox', 'I accept the terms'],
    ]);
    expect(h).toContain('<legend');
    expect(text(/<legend[^>]*>([\s\S]*?)<\/legend>/.exec(h)?.[1] ?? '')).toBe('Plan');
  });

  it('ties every error message to its control and marks the control invalid', () => {
    const expected: Record<string, string> = {
      'Full name': 'Enter your full name.',
      Email: 'Enter an email address, like name@example.com.',
      Role: 'Choose a role.',
    };
    for (const t of controls(h)) {
      const n = nameOf(h, t);
      const msg = expected[n];
      if (msg === undefined) continue;
      expect(attr(t, 'aria-invalid')).toBe('true');
      const ids = (attr(t, 'aria-describedby') ?? '').split(' ');
      expect(ids.map((i) => text(byId(h, i)))).toContain(msg);
    }
    const group = tags(h, 'fieldset')[0] ?? '';
    expect(attr(group, 'aria-invalid')).toBe('true');
    expect((attr(group, 'aria-describedby') ?? '').split(' ').map((i) => text(byId(h, i)))).toContain('Choose a plan.');
    const box = controls(h).find((t) => attr(t, 'type') === 'checkbox') ?? '';
    expect(attr(box, 'aria-invalid')).toBe('true');
    expect(box.includes(' required')).toBe(true);
    const termsError = attr(box, 'aria-describedby') ?? '';
    expect(text(byId(h, termsError))).toBe('Accept the terms to continue.');
    expect(h.includes(`id="${termsError}" role="alert"`)).toBe(true);
  });

  it('announces each error in a role=alert element', () => {
    const alerts = [...h.matchAll(/<[a-z0-9]+[^>]*role="alert"[^>]*>([\s\S]*?)<\/[a-z0-9]+>/g)].map((m) => text(m[1] ?? ''));
    expect(alerts).toEqual(['Enter your full name.', 'Enter an email address, like name@example.com.', 'Choose a role.', 'Choose a plan.', 'Accept the terms to continue.']);
  });

  it('has an error summary whose links point at each field', () => {
    const summary = /<div[^>]*data-testid="error-summary"[^>]*>([\s\S]*?)<\/div>/.exec(h)?.[1] ?? '';
    expect(text(/<h2[^>]*>([\s\S]*?)<\/h2>/.exec(summary)?.[1] ?? '')).toBe('There are 5 problems');
    const links = [...summary.matchAll(/<a\s[^>]*>[\s\S]*?<\/a>/g)].map((m) => [attr(m[0], 'href'), text(m[0])]);
    const ids = controls(h).filter((t) => attr(t, 'type') !== 'radio' || attr(t, 'value') === 'free').map((t) => `#${attr(t, 'id')}`);
    expect(links).toEqual([
      [ids[0], 'Enter your full name.'],
      [ids[1], 'Enter an email address, like name@example.com.'],
      [ids[2], 'Choose a role.'],
      [ids[3], 'Choose a plan.'],
      [ids[4], 'Accept the terms to continue.'],
    ]);
    expect(ids).toHaveLength(5);
    expect(attr(/<div[^>]*data-testid="error-summary"[^>]*>/.exec(h)?.[0] ?? '', 'tabindex')).toBe('-1');
  });

  it('has a submit button and a named form', () => {
    expect(tags(h, 'button').map((b) => attr(b, 'type'))).toEqual(['submit']);
    expect(text(/<button[^>]*type="submit"[^>]*>([\s\S]*?)<\/button>/.exec(h)?.[1] ?? '')).toBe('Create account');
    expect(attr(tags(h, 'form')[0] ?? '', 'aria-label')).toBe('Create account');
  });
});

describe('DataList', () => {
  const h = html('data-list');
  it('names the table with a caption and marks no column sorted at first', () => {
    expect(tags(h, 'table')).toHaveLength(1);
    expect(text(/<caption[^>]*>([\s\S]*?)<\/caption>/.exec(h)?.[1] ?? '')).toBe('Orders');
    expect(tags(h, 'th').map((t) => attr(t, 'scope'))).toEqual(['col', 'col', 'col']);
    expect(tags(h, 'th').map((t) => attr(t, 'aria-sort'))).toEqual([undefined, undefined, undefined]);
  });
  it('has a named pagination nav with the current page marked', () => {
    const nav = tags(h, 'nav').filter((t) => attr(t, 'aria-label') === 'Orders pages');
    expect(nav).toHaveLength(1);
    const orders = /<nav[^>]*aria-label="Orders pages"[^>]*>[\s\S]*?<\/nav>/.exec(h)?.[0] ?? '';
    expect([...orders.matchAll(/<[a-z]+[^>]*aria-current="page"[^>]*>([\s\S]*?)<\/(?:button|a)>/g)].map((m) => text(m[1] ?? ''))).toEqual(['1']);
    expect([...orders.matchAll(/<(?:button|a)[^>]*>([\s\S]*?)<\/(?:button|a)>/g)].map((m) => attr(m[0], 'aria-label'))).toEqual(['Previous page', 'Page 1', 'Page 2', 'Next page']);
  });
  it('announces loading once, on a busy region, with hidden placeholders', () => {
    expect(h.match(/aria-busy="true"/g)).toHaveLength(1);
    expect(h.match(/role="status"/g)).toHaveLength(1);
    expect(text(/<p role="status">([\s\S]*?)<\/p>/.exec(h)?.[1] ?? '')).toBe('Loading orders…');
    expect(h.match(/<span[^>]*aria-hidden="true"[^>]*ds-skeleton/g)?.length).toBe(3);
  });
  it('renders the empty state with a level-3 heading', () => {
    expect(h.match(/<h3[^>]*>[^<]*<\/h3>/g)?.map(text)).toEqual(['No orders yet']);
  });
});

describe('AppShell', () => {
  const h = html('app-shell');
  it('has a bar with a level-2 heading, a named tablist and one menu trigger', () => {
    expect(h.match(/<h2[^>]*>Projects<\/h2>/g)).toHaveLength(1);
    expect(tags(h, 'header').filter((t) => (attr(t, 'class') ?? '').includes('ds-app-bar'))).toHaveLength(1);
    expect(tags(h, 'div').filter((t) => attr(t, 'role') === 'tablist').map((t) => attr(t, 'aria-label'))).toEqual(['Project sections']);
    expect(tags(h, 'button').filter((t) => attr(t, 'role') === 'tab').length).toBe(3);
    const trigger = tags(h, 'button').filter((t) => attr(t, 'aria-haspopup') === 'menu');
    expect(trigger.map((t) => attr(t, 'aria-expanded'))).toEqual(['false']);
  });
  it('shows one selected tab and its card', () => {
    const tabs = tags(h, 'button').filter((t) => attr(t, 'role') === 'tab');
    expect(tabs.map((t) => attr(t, 'aria-selected'))).toEqual(['true', 'false', 'false']);
    expect(h.match(/<h3[^>]*>Build status<\/h3>/g)).toHaveLength(1);
  });
});

describe('the patterns folder imports only the package index', () => {
  const sources = readdirSync(FOLDER).filter((f) => f.endsWith('.tsx'));
  const specifiers = (src: string): string[] => [...src.matchAll(/(?:from|import)\s*\(?\s*['"]([^'"]+)['"]/g)].map((m) => m[1] ?? '');
  it('finds the three pages, so an empty scan cannot pass', () => {
    expect(sources.sort()).toEqual(['AppShell.page.tsx', 'DataList.page.tsx', 'Form.page.tsx']);
  });
  it('imports the ui package by its bare name, never a deep path', () => {
    for (const f of sources) {
      const ui = specifiers(readFileSync(join(FOLDER, f), 'utf8')).filter((s) => s.includes('ds-scope') || s.includes('packages/ui') || s.includes('components/'));
      expect([...new Set(ui)], f).toEqual(['@ds-scope/ui']);
    }
  });
  it('the scan is live: a deep import is seen', () => {
    expect(specifiers(`import { Input } from '@ds-scope/ui/src/components/Input/Input.tsx';`)).toEqual(['@ds-scope/ui/src/components/Input/Input.tsx']);
  });
});
