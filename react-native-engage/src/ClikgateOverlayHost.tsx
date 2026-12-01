import * as React from 'react';
import type { ViewStyle } from 'react-native';

import { Boundary } from './internal/Boundary';
import { gateState, subscribeToGate } from './internal/gate';
import { guard } from './internal/guard';
import type { NativeProps } from './specs/ClikgateOverlayHostViewNativeComponent';

declare const require: (name: string) => unknown;

type NativeHost = React.ComponentType<NativeProps>;
let nativeHost: NativeHost | null | undefined;

function loadNativeHost(): NativeHost | null {
  if (nativeHost === undefined) {
    nativeHost = guard('host.render', null, () => {
      const spec =
        require('./specs/ClikgateOverlayHostViewNativeComponent') as {
          default?: NativeHost;
        } | null;
      return spec?.default ?? null;
    });
  }
  return nativeHost;
}

/** Out of the layout and without a size: it is in the window, and that is all it is for. */
const NOWHERE: ViewStyle = {
  position: 'absolute',
  left: 0,
  top: 0,
  width: 0,
  height: 0,
};

function Host(): React.ReactElement | null {
  const gate = React.useSyncExternalStore(subscribeToGate, gateState);
  if (!gate.on) return null;
  const Native = loadNativeHost();
  if (Native === null) return null;
  return <Native style={NOWHERE} pointerEvents="none" />;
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

/** Tests only: looks for the native view again. */
export function resetHostForTests(): void {
  nativeHost = undefined;
}
