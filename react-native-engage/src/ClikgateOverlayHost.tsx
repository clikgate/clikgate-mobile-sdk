import * as React from 'react';

import { Boundary } from './internal/Boundary';
import { gateState, subscribeToGate } from './internal/gate';
import { guard } from './internal/guard';
import { tell } from './internal/native';

/** How many hosts are in the app's tree with in-app messages on (one, unless the app made a mistake). */
let hosts = 0;

/**
 * Draws nothing and holds nothing: there is no view behind it. While at least one host is in the
 * app's tree and in-app messages are on, messages may show over the app: the native add-on is
 * told when that becomes true, and told again when it stops being true (the last host was taken
 * out, or messages went off).
 */
function Host(): null {
  const on = React.useSyncExternalStore(subscribeToGate, gateState).on;
  React.useEffect(() => {
    if (!on) return undefined;
    if (++hosts === 1) tell('attachOverlays');
    return () => {
      if (--hosts === 0) tell('detachOverlays');
    };
  }, [on]);
  return null;
}

/**
 * Lets messages show over your app: bottom sheets, dialogs and full-screen messages, and the
 * preview of any message on a paired phone. Put it once in your root component, next to your
 * navigation (it has no children and takes no space):
 *
 * ```tsx
 * <>
 *   <NavigationContainer>…</NavigationContainer>
 *   <ClikgateOverlayHost />
 * </>
 * ```
 *
 * It draws nothing itself. The native Clikgate Engage add-on draws each message above the app
 * with native views, and takes it away again; the app underneath is never changed.
 */
export function ClikgateOverlayHost(): React.ReactElement | null {
  return guard('host.render', null, () => (
    <Boundary site="host.render">
      <Host />
    </Boundary>
  ));
}

/** Tests only: as when the app has just started. */
export function resetHostForTests(): void {
  hosts = 0;
}
