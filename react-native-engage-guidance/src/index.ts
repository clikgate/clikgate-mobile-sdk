import type { ReactElement, ReactNode } from 'react';
import type { ViewProps } from 'react-native';

import type { Spec } from './specs/NativeClikgateEngageGuidance';

// React, React Native and the native module are looked up where they are first needed, so importing this package
// runs nothing of them.
declare const require: (name: string) => any;

/** The version of @clikgate/react-native-engage-guidance (package.json). */
export const VERSION = '3.1.0';

/** What `<ClikgateAnchor>` sets as the view's `nativeID`: the native add-ons find anchors by it. */
const PREFIX = 'clikgate-anchor:';

let installed = false;

/**
 * Makes the app able to show tooltips, coach marks, spotlights and widgets. Call it once when your JavaScript
 * starts, before or after `ClikgateMessages.configure`. More calls change nothing.
 *
 * They are drawn by the native add-ons, so this only asks them to install. Returns true when they are installed.
 * Returns false, never throws, and changes nothing when the native add-ons aren't in this build (web, Expo Go, an
 * app not rebuilt since the package was added) or when they and Clikgate Engage aren't the same version: these
 * messages are then never sent to this app.
 */
export function installGuidance(): boolean {
  if (!installed) {
    try {
      const native = (
        require('./specs/NativeClikgateEngageGuidance') as {
          default?: Spec | null;
        }
      ).default;
      installed = native?.install() === true;
    } catch {
      // Not linked, or the native side failed: the app runs as before
    }
  }
  if (!installed && __DEV__) {
    console.warn(
      '[Clikgate] Guidance not installed: rebuild the app after adding @clikgate/react-native-engage-guidance, with @clikgate/react-native-engage of the same version.'
    );
  }
  return installed;
}

export interface ClikgateAnchorProps extends ViewProps {
  /** The anchor's stable name, for example `deposit_button`: what marketers pick in Clikgate. */
  name: string;
  children?: ReactNode;
}

/**
 * Marks what it wraps as an element a tooltip, coach mark or spotlight may point at, under a stable `name`. It is a
 * plain `View` (it takes a View's props) that the native add-ons find by name; it records nothing of what is on
 * screen. Without the add-ons it is just the View.
 */
export function ClikgateAnchor({
  name,
  ...props
}: ClikgateAnchorProps): ReactElement {
  return require('react').createElement(require('react-native').View, {
    ...props,
    nativeID: PREFIX + name,
    collapsable: false,
  });
}
