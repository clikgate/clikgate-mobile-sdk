import * as React from 'react';

import { Boundary } from './internal/Boundary';
import { gateState, subscribeToGate } from './internal/gate';
import { guard } from './internal/guard';
import { tell } from './internal/native';

/**
 * Draws nothing and holds nothing: there is no view behind it. While it is in the app's tree and
 * in-app messages are on, the native add-on is told that messages may show over the app: when
 * that becomes true, and again each time it becomes true again (messages were switched off and
 * on, or the host was taken out and put back).
 */
function Host(): null {
  const on = React.useSyncExternalStore(subscribeToGate, gateState).on;
  React.useEffect(() => {
    if (on) tell('attachOverlays');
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
