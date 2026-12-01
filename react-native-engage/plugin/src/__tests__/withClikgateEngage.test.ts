import { type ExportedConfig, WarningAggregator } from '@expo/config-plugins';

import withClikgateEngage, {
  NEW_ARCHITECTURE_WARNING,
  newArchitectureOff,
} from '../index';

const baseConfig = (extra: object = {}): ExportedConfig =>
  ({ name: 'My App', slug: 'my-app', ...extra }) as ExportedConfig;

afterEach(() => {
  jest.restoreAllMocks();
});

describe('the Expo config plugin', () => {
  it('changes nothing in the app’s config: no mod, no permission, no plist key', () => {
    const config = baseConfig({
      ios: { bundleIdentifier: 'com.example.app', infoPlist: { A: 1 } },
      android: { package: 'com.example.app', permissions: ['CAMERA'] },
    });
    const before = JSON.stringify(config);
    const after = withClikgateEngage(config);
    const { _internal, ...rest } = after as ExportedConfig & {
      _internal?: unknown;
    };
    expect(JSON.stringify(rest)).toBe(before);
    expect(after.mods).toBeUndefined();
    // Run once: the package's name and version are what Expo remembers of it
    expect(JSON.stringify(_internal)).toContain(
      '@clikgate/react-native-engage'
    );
  });

  it('says nothing for an app on the New Architecture', () => {
    const android = jest
      .spyOn(WarningAggregator, 'addWarningAndroid')
      .mockImplementation(() => {});
    const ios = jest
      .spyOn(WarningAggregator, 'addWarningIOS')
      .mockImplementation(() => {});
    withClikgateEngage(baseConfig());
    withClikgateEngage(baseConfig({ newArchEnabled: true }));
    expect(android).not.toHaveBeenCalled();
    expect(ios).not.toHaveBeenCalled();
  });

  it('warns at prebuild when the app switches the New Architecture off', () => {
    const android = jest
      .spyOn(WarningAggregator, 'addWarningAndroid')
      .mockImplementation(() => {});
    const ios = jest
      .spyOn(WarningAggregator, 'addWarningIOS')
      .mockImplementation(() => {});
    withClikgateEngage(baseConfig({ newArchEnabled: false }));
    expect(android).toHaveBeenCalledWith(
      '@clikgate/react-native-engage',
      NEW_ARCHITECTURE_WARNING
    );
    expect(ios).toHaveBeenCalledWith(
      '@clikgate/react-native-engage',
      NEW_ARCHITECTURE_WARNING
    );
  });

  it('warns for the platform that switches it off, and only for that one', () => {
    expect(newArchitectureOff({ android: { newArchEnabled: false } })).toEqual({
      ios: false,
      android: true,
    });
    expect(newArchitectureOff({ ios: { newArchEnabled: false } })).toEqual({
      ios: true,
      android: false,
    });
    expect(newArchitectureOff({ newArchEnabled: 'false' })).toEqual({
      ios: true,
      android: true,
    });
    expect(newArchitectureOff({})).toEqual({ ios: false, android: false });
    expect(newArchitectureOff(undefined as never)).toEqual({
      ios: false,
      android: false,
    });
  });
});
