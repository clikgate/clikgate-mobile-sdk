/**
 * What the package costs an app that has it installed: at import nothing at all, and nothing
 * until the app calls configure. With no published message the native add-on then stays asleep by
 * itself; this file is about the JavaScript side.
 */
import { createNative } from './harness';

afterEach(() => {
  jest.useRealTimers();
  jest.restoreAllMocks();
});

function counted() {
  jest.resetModules();
  const loads = { module: 0, place: 0, sdk: 0 };
  const native = createNative();
  (globalThis as { nativeFabricUIManager?: unknown }).nativeFabricUIManager =
    {};
  jest.doMock('../specs/NativeClikgateMessages', () => {
    loads.module++;
    return { __esModule: true, default: native };
  });
  jest.doMock('../specs/ClikgatePlaceViewNativeComponent', () => {
    loads.place++;
    return { __esModule: true, default: 'ClikgatePlaceView' };
  });
  jest.doMock(
    '@clikgate/react-native',
    () => {
      loads.sdk++;
      return { VERSION: '2.1.8' };
    },
    { virtual: true }
  );
  return { loads, native };
}

it('importing the package loads no native module, no native view and no Clikgate SDK, starts no timer and says nothing', () => {
  const { loads, native } = counted();
  const output = ['log', 'info', 'warn', 'error', 'debug'].map((level) =>
    jest.spyOn(console, level as 'log').mockImplementation(() => {})
  );
  const timers = [
    'setTimeout',
    'setInterval',
    'setImmediate',
    'requestAnimationFrame',
  ].map((name) => jest.spyOn(globalThis, name as 'setTimeout'));
  const started = process.hrtime.bigint();
  const api = require('../index');
  const took = Number(process.hrtime.bigint() - started) / 1e6;
  expect(loads).toEqual({ module: 0, place: 0, sdk: 0 });
  for (const fn of Object.values(native)) {
    expect((fn as jest.Mock).mock.calls).toEqual([]);
  }
  for (const spy of [...output, ...timers]) expect(spy).not.toHaveBeenCalled();
  expect(Object.keys(api).sort()).toEqual([
    'ClikgateMessages',
    'ClikgateOverlayHost',
    'ClikgatePlace',
    'ClikgateScreen',
    'VERSION',
  ]);
  // For the record (the limit for the whole add-on at an app's start is 20 ms; under jest this
  // includes compiling the package's own files the first time)
  process.stdout.write(
    `startup: importing the package took ${took.toFixed(2)} ms\n`
  );
});

it('components on screen before configure load nothing either', () => {
  const { loads, native } = counted();
  const api = require('../index');
  const React = require('react');
  const renderer = require('react-test-renderer');
  let tree: { toJSON: () => unknown; unmount: () => void };
  renderer.act(() => {
    tree = renderer.create(
      React.createElement(
        React.Fragment,
        null,
        React.createElement(api.ClikgatePlace, { name: 'home_top' }),
        React.createElement(api.ClikgateOverlayHost)
      )
    );
  });
  expect(tree!.toJSON()).toBeNull();
  expect(loads).toEqual({ module: 0, place: 0, sdk: 0 });
  // Not one call into the native module, the overlay host's included
  for (const [name, fn] of Object.entries(native)) {
    expect([name, (fn as jest.Mock).mock.calls]).toEqual([name, []]);
  }
  renderer.act(() => tree.unmount());
  for (const [name, fn] of Object.entries(native)) {
    expect([name, (fn as jest.Mock).mock.calls]).toEqual([name, []]);
  }
});

it('configure is what wakes it: one look at the build, one call to the native add-on, one listener', async () => {
  const { loads, native } = counted();
  const api = require('../index');
  const started = process.hrtime.bigint();
  const answer = api.ClikgateMessages.configure({
    signingKeys: ['cgpk_live_x'],
  });
  const took = Number(process.hrtime.bigint() - started) / 1e6;
  await answer;
  expect(loads).toEqual({ module: 1, place: 0, sdk: 1 });
  expect(native.info).toHaveBeenCalledTimes(1);
  expect(native.configure).toHaveBeenCalledTimes(1);
  expect(native.addListener).toHaveBeenCalledTimes(1);
  // No overlay host is on screen: the add-on isn't told that messages may show over the app
  expect(native.attachOverlays).not.toHaveBeenCalled();
  process.stdout.write(
    `startup: configure returned to the app after ${took.toFixed(2)} ms\n`
  );
});
