import * as React from 'react';

import { ClikgateMessages } from '../ClikgateMessages';

export interface ClikgateScreenProps {
  /** The screen's name, as your team sees it in the dashboard (for example `wallet`). */
  name: string;
}

/**
 * Tells in-app messages which screen the person is on, from inside the screen:
 *
 * ```tsx
 * function WalletScreen() {
 *   return (
 *     <>
 *       <ClikgateScreen name="wallet" />
 *       …
 *     </>
 *   );
 * }
 * ```
 *
 * It calls `ClikgateMessages.setScreen(name)` when it mounts and whenever `name` changes. It
 * renders nothing, takes no children and changes nothing around it.
 *
 * A screen you come back to without it mounting again (the screen under another one in a stack,
 * a tab) isn't reported again. Mount it only while the screen is in front (with React
 * Navigation: `{useIsFocused() ? <ClikgateScreen name="wallet" /> : null}`), or report screens
 * from your navigation container's `onReady` and `onStateChange` instead.
 */
export function ClikgateScreen(props: ClikgateScreenProps): null {
  // React calls a component without props to find it in the code (for the stack of an error or a
  // warning), outside any render: then there is nothing to report and no hook may run. In a
  // render props is always an object, so the hooks below run in every render or in none.
  if (props == null) return null;
  // eslint-disable-next-line react-hooks/rules-of-hooks -- see above: never false in a render
  return useScreen(props.name);
}

function useScreen(name: unknown): null {
  React.useEffect(() => {
    // setScreen ignores a name that isn't one, and never throws
    if (typeof name === 'string') ClikgateMessages.setScreen(name);
  }, [name]);
  return null;
}
