import { built, cssValue, cssVarName } from '@ds-scope/tokens';

const isSpacing = (path: string): boolean => /^(spacing|space)\./.test(path);

/** Every spacing token (the spacing scale and the inset, stack and inline roles), each drawn as a bar of its own length. */
export function SpacingPage() {
  const rows = Object.values(built.shared).filter((t) => isSpacing(t.path));
  return (
    <div>
      <p>Every spacing token, read from the tokens package. The bar is as long as the token&apos;s value.</p>
      <table>
        <thead>
          <tr>
            <th scope="col">Token</th>
            <th scope="col">Variable</th>
            <th scope="col">Value</th>
            <th scope="col">Length</th>
          </tr>
        </thead>
        <tbody>
          {rows.map((t) => (
            <tr key={t.path}>
              <th scope="row">{t.path}</th>
              <td>
                <code>{cssVarName(t.path)}</code>
              </td>
              <td>
                <code>{cssValue(t)}</code>
              </td>
              <td>
                {/* A live swatch: client-only (the CSSOM applies it). If the docs are ever rendered on a server, switch these to CSS variables. */}
                <span role="img" aria-label={`${t.path} length`} data-bar={t.path} style={{ display: 'inline-block', blockSize: '0.5rem', inlineSize: cssValue(t), background: 'currentColor' }} />
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}
