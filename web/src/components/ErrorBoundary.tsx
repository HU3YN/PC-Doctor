import { Component, type ErrorInfo, type ReactNode } from "react";

import { Icon } from "./Bits";

const CHUNK_ERRORS = [
  "Failed to fetch dynamically imported module",
  "Importing a module script failed",
  "error loading dynamically imported module",
];

/** True when a lazy page's file could not be fetched, which happens when
 *  PC Doctor was redeployed while the dashboard was open. */
export function isChunkLoadError(error: unknown): boolean {
  const message = error instanceof Error ? error.message : String(error);
  return CHUNK_ERRORS.some((text) => message.includes(text));
}

type Props = { children: ReactNode };
type State = { error: unknown; failed: boolean };

/** Catches a page that fails to load or render and shows a notice in its
 *  place, so the rest of the app stays usable. Give it a key (the path) so
 *  moving to another page clears the error. */
export class ErrorBoundary extends Component<Props, State> {
  state: State = { error: null, failed: false };

  static getDerivedStateFromError(error: unknown): State {
    return { error, failed: true };
  }

  componentDidCatch(error: unknown, info: ErrorInfo) {
    console.error("PC Doctor could not show this page:", error, info.componentStack);
  }

  render() {
    if (!this.state.failed) return this.props.children;
    const { error } = this.state;
    const reload = (
      <button className="btn" onClick={() => window.location.reload()}>
        Reload
      </button>
    );
    if (isChunkLoadError(error)) {
      return (
        <div className="notice error" role="alert">
          <Icon name="critical" />
          <div className="grow stack-12">
            <span>
              This page could not be loaded - PC Doctor was probably updated while it was open. Reload
              to get the new version.
            </span>
            <span>{reload}</span>
          </div>
        </div>
      );
    }
    const message = error instanceof Error ? error.message : String(error);
    return (
      <div className="notice error" role="alert">
        <Icon name="critical" />
        <div className="grow stack-12">
          <span>Something went wrong showing this page.</span>
          <code>{message}</code>
          <span className="row">
            {reload}
            <a href="/">Back to the runs list</a>
          </span>
        </div>
      </div>
    );
  }
}
