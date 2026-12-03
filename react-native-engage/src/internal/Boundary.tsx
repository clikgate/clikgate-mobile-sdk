import * as React from 'react';

import { type GuardSite, failed } from './guard';
import { tellPlaceFailed } from './native';

interface BoundaryProps {
  /** The guarded step the children belong to. */
  site: GuardSite;
  /** The place the children draw, when they draw one: its native place is told of a failure. */
  placeKey?: string | null;
  children?: React.ReactNode;
}

interface BoundaryState {
  failed: boolean;
}

/**
 * The error boundary around everything this package renders. It only ever wraps this package's
 * own components, never the app's: an error thrown while one of them renders, mounts or updates
 * ends here. The component then renders nothing, and the app's own tree is as it was without it.
 */
export class Boundary extends React.Component<BoundaryProps, BoundaryState> {
  override state: BoundaryState = { failed: false };

  static getDerivedStateFromError(): BoundaryState {
    return { failed: true };
  }

  override componentDidCatch(error: unknown): void {
    try {
      failed(this.props.site, error);
      const placeKey = this.props.placeKey;
      if (typeof placeKey === 'string') {
        tellPlaceFailed(placeKey, 'render_failed');
      }
    } catch {
      // Nothing that goes wrong while noting a failure may leave this component
    }
  }

  override render(): React.ReactNode {
    return this.state.failed ? null : this.props.children;
  }
}
