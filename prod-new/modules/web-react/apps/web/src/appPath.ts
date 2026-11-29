/** A template is an absolute in-app path: one leading slash, then segments of letters, digits and `_ - . ~`, with `{name}` placeholders. */
const TEMPLATE = /^\/(?!\/)[\w\-.~/{}]*$/;
const PLACEHOLDER = /\{([A-Za-z][A-Za-z0-9]*)\}/g;

/**
 * The ONE way an in-app link is written when it carries a value: `href={appPath('/accounts/{id}', { id })}`. The template is a
 * string literal (the guard checks), each parameter fills one `{name}` as ONE path segment, and a value that would not stay one
 * segment is REFUSED with an error rather than repaired: an empty value, `.` or `..` (a dot segment moves the path up), and a
 * lone surrogate (it cannot be encoded). `/`, `?`, `#`, `%`, spaces and non-ASCII are encoded, so they cannot leave the segment.
 * A placeholder without a parameter, and a parameter without a placeholder, are refused too (a typo shows at once).
 */
export function appPath(template: string, params: Readonly<Record<string, string>> = {}): string {
  if (!TEMPLATE.test(template)) throw new Error('appPath: the template must be one absolute in-app path');
  if (template.split('/').some((segment) => segment === '.' || segment === '..')) throw new Error('appPath: the template holds a dot segment');
  for (const name in params) if (!template.includes('{' + name + '}')) throw new Error('appPath: a parameter has no placeholder in the template');
  return template.replace(PLACEHOLDER, (_match: string, name: string) => {
    const value = params[name];
    if (typeof value !== 'string' || value === '' || value === '.' || value === '..') throw new Error('appPath: a parameter value is missing or is not one path segment');
    return encodeURIComponent(value);
  });
}
