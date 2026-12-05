import { Component } from 'react';
import type { ReactNode } from 'react';

interface State {
  readonly error: Error | undefined;
}

/** Catches what a component page throws while it loads or renders (a README that failed to load, a section that no longer parses) and shows it, naming the component, instead of a blank page. */
export class SectionBoundary extends Component<{ readonly name: string; readonly children?: ReactNode }, State> {
  override state: State = { error: undefined };

  static getDerivedStateFromError(error: unknown): State {
    return { error: error instanceof Error ? error : new Error(String(error)) };
  }

  override render(): ReactNode {
    const { error } = this.state;
    if (error === undefined) return this.props.children;
    return <p role="alert">{`Component ${this.props.name}: the page could not be shown (${error.message}).`}</p>;
  }
}
