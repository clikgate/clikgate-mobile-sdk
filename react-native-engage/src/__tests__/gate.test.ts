/**
 * Where in-app messages may run: the platform, the architecture, the native code in the build, the
 * Clikgate SDK next to this package and the release the native code was built from. Anywhere else
 * the package refuses to start, says so in one line, and every call does nothing.
 */
import { KEYS, createNative, launch } from './harness';

afterEach(() => {
  jest.restoreAllMocks();
});

const OFF = 'In-app messages are off.';

async function configure(app: ReturnType<typeof launch>) {
  return app.api.ClikgateMessages.configure({ signingKeys: KEYS });
}

describe('before the app asks for in-app messages', () => {
  it('nothing is looked at: no native call, no line, no listener', () => {
    const app = launch();
    expect(app.api.ClikgateMessages.status()).toEqual({
      on: false,
      reason: 'not_configured',
    });
    expect(app.native!.info).not.toHaveBeenCalled();
    expect(app.native!.configure).not.toHaveBeenCalled();
    expect(app.native!.addListener).not.toHaveBeenCalled();
    expect(app.lines()).toEqual([]);
    expect(app.actionListeners()).toBe(0);
  });

  it('a place and the overlay host draw nothing and create no native view', () => {
    const app = launch();
    const { React, renderer } = app;
    let tree!: ReturnType<typeof renderer.create>;
    renderer.act(() => {
      tree = renderer.create(
        React.createElement(
          React.Fragment,
          null,
          React.createElement(app.api.ClikgatePlace, { name: 'home_top' }),
          React.createElement(app.api.ClikgateOverlayHost)
        )
      );
    });
    expect(tree.toJSON()).toBeNull();
    expect(app.native!.info).not.toHaveBeenCalled();
    expect(app.native!.attachOverlays).not.toHaveBeenCalled();
    renderer.act(() => tree.unmount());
    expect(app.native!.attachOverlays).not.toHaveBeenCalled();
  });
});

describe('a build in which in-app messages can run', () => {
  it('starts them, and says nothing', async () => {
    const app = launch();
    await expect(configure(app)).resolves.toBe(true);
    expect(app.api.ClikgateMessages.status()).toEqual({
      on: true,
      reason: null,
    });
    expect(app.native!.info).toHaveBeenCalledTimes(1);
    expect(app.native!.configure).toHaveBeenCalledTimes(1);
    expect(app.lines()).toEqual([]);
  });

  it('runs on iOS and on Android', async () => {
    for (const platform of ['ios', 'android']) {
      const app = launch({ platform });
      await expect(configure(app)).resolves.toBe(true);
      jest.restoreAllMocks();
    }
  });
});

describe('a build in which they cannot run', () => {
  async function refused(
    options: Parameters<typeof launch>[0],
    reason: string
  ) {
    const app = launch(options);
    await expect(configure(app)).resolves.toBe(false);
    expect(app.api.ClikgateMessages.status()).toEqual({ on: false, reason });
    // Asked again and again, the answer and the single line stay the same
    await expect(configure(app)).resolves.toBe(false);
    await expect(configure(app)).resolves.toBe(false);
    if (app.native) expect(app.native.configure).not.toHaveBeenCalled();
    return app;
  }

  it('another platform: off, without a word', async () => {
    for (const platform of ['web', 'windows', 'macos']) {
      const app = await refused({ platform }, 'unsupported_platform');
      expect(app.lines()).toEqual([]);
      expect(app.native!.info).not.toHaveBeenCalled();
      jest.restoreAllMocks();
    }
  });

  it("React Native's old architecture: off, one line, the native module never touched", async () => {
    const app = await refused({ newArchitecture: false }, 'old_architecture');
    expect(app.lines()).toEqual([
      "[Clikgate Engage] Clikgate Engage needs React Native's New Architecture, as @clikgate/react-native does. " +
        OFF,
    ]);
    expect(app.native!.info).not.toHaveBeenCalled();
  });

  it('the native code is not in the build: off, one line', async () => {
    const app = await refused({ native: null }, 'not_linked');
    expect(app.lines()).toHaveLength(1);
    expect(app.lines()[0]).toContain("its native code isn't in this build");
    expect(app.lines()[0]).toContain(OFF);
  });

  it('the Clikgate SDK is not installed: off, one line', async () => {
    const app = await refused({ sdkInstalled: false }, 'sdk_missing');
    expect(app.lines()).toHaveLength(1);
    expect(app.lines()[0]).toContain(
      'needs the Clikgate SDK (@clikgate/react-native) 2.1.8 or later'
    );
    expect(app.native!.info).not.toHaveBeenCalled();
  });

  it('the Clikgate SDK is older than this release needs: off, one line with both versions', async () => {
    const app = await refused({ sdk: '2.1.7' }, 'sdk_too_old');
    expect(app.lines()).toEqual([
      '[Clikgate Engage] Clikgate Engage 3.0.0 needs the Clikgate SDK (@clikgate/react-native) 2.1.8 or later; ' +
        'this app has 2.1.7. ' +
        OFF,
    ]);
    expect(app.native!.info).not.toHaveBeenCalled();
  });

  it('the Clikgate SDK cannot say its version: off, one line', async () => {
    for (const sdk of [undefined, null, 7, 'next']) {
      const app = await refused({ sdk }, 'sdk_too_old');
      expect(app.lines()).toHaveLength(1);
      jest.restoreAllMocks();
    }
  });

  it('the Clikgate SDK is a major version this release was not made for: off, one line', async () => {
    const app = await refused({ sdk: '3.0.0' }, 'sdk_too_new');
    expect(app.lines()).toHaveLength(1);
    expect(app.lines()[0]).toContain(
      'versions before 3.0.0; this app has 3.0.0'
    );
  });

  it('the native code was built from another release (an over-the-air update): off, one line', async () => {
    for (const info of [
      () => ({ bridge: 2, version: '1.4.0' }),
      () => ({ bridge: 0, version: '0.9.0' }),
      () => ({}),
      () => null,
      () => 'nonsense',
      () => {
        throw new Error('gone');
      },
    ]) {
      const native = createNative({ info: jest.fn(info) });
      const app = await refused({ native }, 'native_mismatch');
      const lines = app
        .lines()
        .filter((line) => line.includes("don't go together"));
      expect(lines).toHaveLength(1);
      expect(native.info).toHaveBeenCalledTimes(1);
      jest.restoreAllMocks();
    }
  });

  it('every call is safe and does nothing', async () => {
    const app = await refused({ sdk: '1.0.0' }, 'sdk_too_old');
    const { ClikgateMessages } = app.api;
    ClikgateMessages.setLanguage('yo');
    ClikgateMessages.setScreen('wallet');
    ClikgateMessages.setEnabled(false);
    ClikgateMessages.setEnabled(true);
    ClikgateMessages.registerAction('open_kyc', () => {});
    ClikgateMessages.registerPaths(['/wallet']);
    ClikgateMessages.clearCache();
    ClikgateMessages.setDebugLogEnabled(true);
    await expect(ClikgateMessages.pair('ABC123')).resolves.toBe(false);
    ClikgateMessages.setTheme({ appearance: 'dark' });
    // "Check my setup" says how far the build got, without asking the native add-on
    await expect(ClikgateMessages.checkSetup()).resolves.toEqual([
      { name: 'react_native_platform', passed: true },
      { name: 'new_architecture', passed: true },
      { name: 'engage_native_code', passed: true },
      { name: 'clikgate_sdk', passed: false },
    ]);
    const native = app.native!;
    for (const [name, fn] of Object.entries(native)) {
      expect([name, (fn as jest.Mock).mock.calls.length]).toEqual([name, 0]);
    }
    expect(app.lines()).toHaveLength(1);
  });

  it('a place and the overlay host draw nothing, and the app around them is untouched', async () => {
    const app = await refused({ newArchitecture: false }, 'old_architecture');
    const { React, renderer } = app;
    const { Text } = require('react-native');
    let tree!: ReturnType<typeof renderer.create>;
    renderer.act(() => {
      tree = renderer.create(
        React.createElement(
          React.Fragment,
          null,
          React.createElement(Text, null, 'above'),
          React.createElement(app.api.ClikgatePlace, { name: 'home_top' }),
          React.createElement(app.api.ClikgateOverlayHost),
          React.createElement(Text, null, 'below')
        )
      );
    });
    const shown = JSON.stringify(tree.toJSON());
    expect(shown).toContain('above');
    expect(shown).toContain('below');
    expect(shown).not.toContain('ClikgatePlaceView');
    expect(shown).not.toContain('ClikgateOverlayHostView');
    // The overlay host says nothing to a build that can't run in-app messages
    expect(app.native!.attachOverlays).not.toHaveBeenCalled();
    renderer.act(() => tree.unmount());
    expect(app.native!.attachOverlays).not.toHaveBeenCalled();
  });
});
