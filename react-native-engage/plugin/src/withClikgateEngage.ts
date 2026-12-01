import type { ConfigPlugin } from '@expo/config-plugins';

const pkg: { name: string; version: string } = require('../../package.json');

/**
 * Expo's tools for config plugins. They come from the app's own `expo` package, which is how
 * Expo offers them to plugins and what every package manager's layout lets this package find;
 * from `@expo/config-plugins` itself where only that can be found.
 */
function configPlugins(): typeof import('@expo/config-plugins') {
  try {
    return require('expo/config-plugins');
  } catch {
    return require('@expo/config-plugins');
  }
}

const { WarningAggregator, createRunOncePlugin } = configPlugins();

/** The plugin takes no options: signing keys, languages and actions are given to `ClikgateMessages.configure`. */
export type ClikgateEngagePluginProps = Record<string, never> | void;

export const NEW_ARCHITECTURE_WARNING =
  "Clikgate Engage needs React Native's New Architecture, as @clikgate/react-native does. " +
  'This app switches it off (newArchEnabled: false): in-app messages will stay off.';

type MaybeNewArch = { newArchEnabled?: unknown } | undefined;

/** True when the app's Expo config switches the New Architecture off, for the app or for one platform. */
export function newArchitectureOff(
  config: MaybeNewArch & { ios?: MaybeNewArch; android?: MaybeNewArch }
): { ios: boolean; android: boolean } {
  const off = (value: unknown) => value === false || value === 'false';
  const all = off(config?.newArchEnabled);
  return {
    ios: all || off(config?.ios?.newArchEnabled),
    android: all || off(config?.android?.newArchEnabled),
  };
}

/**
 * Expo config plugin of `@clikgate/react-native-engage`: `"plugins": ["@clikgate/react-native-engage"]`.
 *
 * The add-on needs nothing changed in the native projects (no permission, no manifest entry, no
 * Info.plist key): autolinking installs it. The plugin changes no file. It warns at prebuild when
 * the app switches the New Architecture off, because in-app messages then stay off.
 */
const withClikgateEngage: ConfigPlugin<ClikgateEngagePluginProps> = (
  config
) => {
  const off = newArchitectureOff(config as never);
  if (off.android) {
    WarningAggregator.addWarningAndroid(pkg.name, NEW_ARCHITECTURE_WARNING);
  }
  if (off.ios) {
    WarningAggregator.addWarningIOS(pkg.name, NEW_ARCHITECTURE_WARNING);
  }
  return config;
};

export default createRunOncePlugin(withClikgateEngage, pkg.name, pkg.version);
