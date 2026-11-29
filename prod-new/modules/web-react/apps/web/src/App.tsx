import { AccountSummary } from './screens/AccountSummary.tsx';
import type { Source } from './source.ts';

export interface AppProps {
  readonly source: Source;
  readonly accountId: number;
}

/** The page frame: the ONE `<main>` and the ONE `<h1>`. A screen renders a `<section>` with an `<h2>`, never either of these. */
export function App({ source, accountId }: AppProps) {
  return (
    <main className="web-app">
      <h1>Account summary</h1>
      <AccountSummary source={source} accountId={accountId} />
    </main>
  );
}
