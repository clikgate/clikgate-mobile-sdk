/** Version of `@clikgate/react-native-engage` (kept equal to package.json by a unit test). */
export const VERSION = '3.0.0';

/**
 * The Clikgate SDK (`@clikgate/react-native`) versions this release works with: from
 * `CLIKGATE_SDK_MIN` up to, and not including, `CLIKGATE_SDK_BELOW`. The package's peer dependency
 * says the same (a unit test keeps them equal). With any other version in the app, in-app messages
 * stay off and one line in the log says why.
 */
export const CLIKGATE_SDK_MIN = '2.2.0';
export const CLIKGATE_SDK_BELOW = '3.0.0';

/**
 * How this JavaScript and the native code of this package talk to each other. The native side
 * names the number it was built with; a JavaScript bundle delivered later (an over-the-air update)
 * runs only against native code that speaks one of the numbers from `BRIDGE_OLDEST` to `BRIDGE`.
 */
export const BRIDGE = 1;
export const BRIDGE_OLDEST = 1;
