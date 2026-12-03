/**
 * Stress: the things an app does thousands of times in a session. After each loop nothing is left
 * behind (no listener, no native view, no running move), nothing failed, and nothing was said.
 * The overlay host has no view: what is counted for it is what it tells the native add-on.
 */
import type { ReactTestRenderer } from 'react-test-renderer';

import {
  type App,
  KEYS,
  PLACE_VIEW,
  heightEvent,
  launch,
  launchConfigured,
} from './harness';

afterEach(() => {
  jest.useRealTimers();
  jest.restoreAllMocks();
});

function count(tree: ReactTestRenderer, type: string): number {
  return tree.root.findAll((node) => (node.type as unknown) === type).length;
}

function nothingLeft(app: App): void {
  expect(app.guard.failureCount()).toBe(0);
  expect(app.lines()).toEqual([]);
  expect(app.actionListeners()).toBe(1);
  expect(app.api.ClikgateMessages.status()).toEqual({ on: true, reason: null });
}

it('300 mounts and unmounts of a screen with two places and the overlay host', async () => {
  const app = await launchConfigured();
  const { React, renderer } = app;
  const { View } = require('react-native');
  const errors = jest.spyOn(console, 'error').mockImplementation(() => {});
  for (let i = 0; i < 300; i++) {
    let tree!: ReactTestRenderer;
    renderer.act(() => {
      tree = renderer.create(
        React.createElement(
          View,
          null,
          React.createElement(app.api.ClikgatePlace, { name: 'home_top' }),
          React.createElement(app.api.ClikgatePlace, { name: 'home_bottom' }),
          React.createElement(app.api.ClikgateOverlayHost)
        )
      );
    });
    expect(count(tree, PLACE_VIEW)).toBe(2);
    // The host told the add-on once for this mount, and never more
    expect(app.native!.attachOverlays).toHaveBeenCalledTimes(i + 1);
    const view = tree.root.findAll((n) => (n.type as unknown) === PLACE_VIEW)[
      i % 2
    ]!;
    renderer.act(() =>
      (view.props.onPlaceHeight as (e: unknown) => void)(
        heightEvent(80 + (i % 7), false)
      )
    );
    renderer.act(() => tree.unmount());
    // And once, as it went, that messages may not show over the app
    expect(app.native!.detachOverlays).toHaveBeenCalledTimes(i + 1);
  }
  expect(errors).not.toHaveBeenCalled();
  nothingLeft(app);
});

it('navigation: 200 trips between two screens, heights arriving for screens that have just gone', async () => {
  jest.useFakeTimers();
  const app = await launchConfigured();
  const { React, renderer } = app;
  const { View, Text } = require('react-native');
  const errors = jest.spyOn(console, 'error').mockImplementation(() => {});
  const Screen = (props: { name: string; place: string }) =>
    React.createElement(
      View,
      null,
      React.createElement(Text, null, props.name),
      React.createElement(app.api.ClikgatePlace, { name: props.place })
    );
  let tree!: ReactTestRenderer;
  renderer.act(() => {
    tree = renderer.create(
      React.createElement(Screen, {
        key: 'home',
        name: 'home',
        place: 'home_top',
      })
    );
  });
  const late: Array<(e: unknown) => void> = [];
  for (let i = 0; i < 200; i++) {
    const home = i % 2 === 1;
    const view = tree.root.findAll(
      (n) => (n.type as unknown) === PLACE_VIEW
    )[0]!;
    const say = view.props.onPlaceHeight as (e: unknown) => void;
    renderer.act(() => say(heightEvent(100, i % 3 === 0)));
    late.push(say);
    app.api.ClikgateMessages.setScreen(home ? 'home' : 'wallet');
    renderer.act(() => {
      tree.update(
        home
          ? React.createElement(Screen, {
              key: 'home',
              name: 'home',
              place: 'home_top',
            })
          : React.createElement(Screen, {
              key: 'wallet',
              name: 'wallet',
              place: 'wallet_card',
            })
      );
    });
    // The screen that has just gone still hears from its native view once
    renderer.act(() => late[late.length - 1]!(heightEvent(60, true)));
    renderer.act(() => {
      jest.advanceTimersByTime(30);
    });
    expect(count(tree, PLACE_VIEW)).toBe(1);
  }
  renderer.act(() => tree.unmount());
  const frames = jest.spyOn(globalThis, 'requestAnimationFrame');
  renderer.act(() => {
    jest.advanceTimersByTime(2000);
  });
  expect(frames).not.toHaveBeenCalled();
  expect(errors).not.toHaveBeenCalled();
  expect(app.native!.setScreen).toHaveBeenCalledTimes(200);
  nothingLeft(app);
});

it('fast refresh: configure and the same registrations 500 times over', async () => {
  const app = await launchConfigured();
  const { ClikgateMessages } = app.api;
  for (let i = 0; i < 500; i++) {
    await ClikgateMessages.configure({
      signingKeys: KEYS,
      actions: { open_kyc: () => {}, show_offer: () => {} },
      paths: ['/wallet', '/offers'],
    });
    ClikgateMessages.registerAction('open_kyc', () => {});
    ClikgateMessages.registerPaths(['/wallet']);
    ClikgateMessages.setScreen('home');
  }
  // The native add-on hears the same two actions and the same two paths, never more
  const lastStart = app.native!.configure.mock.calls.at(-1)![0] as {
    actions: string[];
    paths: string[];
  };
  expect(lastStart.actions).toEqual(['open_kyc', 'show_offer']);
  expect(lastStart.paths).toEqual(['/wallet', '/offers']);
  expect(app.native!.registerPaths).not.toHaveBeenCalled();
  expect(app.native!.info).toHaveBeenCalledTimes(1);
  nothingLeft(app);
});

it('fast refresh of a mounted place: remounted 200 times in place, with a message in it', async () => {
  const app = await launchConfigured();
  const { React, renderer } = app;
  let tree!: ReactTestRenderer;
  renderer.act(() => {
    tree = renderer.create(
      React.createElement(app.api.ClikgatePlace, { key: 0, name: 'home_top' })
    );
  });
  for (let i = 1; i <= 200; i++) {
    const view = tree.root.findAll(
      (n) => (n.type as unknown) === PLACE_VIEW
    )[0]!;
    renderer.act(() =>
      (view.props.onPlaceHeight as (e: unknown) => void)(heightEvent(96, false))
    );
    renderer.act(() => {
      tree.update(
        React.createElement(app.api.ClikgatePlace, { key: i, name: 'home_top' })
      );
    });
    expect(count(tree, PLACE_VIEW)).toBe(1);
  }
  renderer.act(() => tree.unmount());
  nothingLeft(app);
});

it('switching in-app messages off and on 300 times with places on screen', async () => {
  const app = await launchConfigured();
  const { React, renderer } = app;
  const { View } = require('react-native');
  let tree!: ReactTestRenderer;
  renderer.act(() => {
    tree = renderer.create(
      React.createElement(
        View,
        null,
        React.createElement(app.api.ClikgatePlace, { name: 'home_top' }),
        React.createElement(app.api.ClikgateOverlayHost)
      )
    );
  });
  expect(app.native!.attachOverlays).toHaveBeenCalledTimes(1);
  for (let i = 0; i < 300; i++) {
    renderer.act(() => app.api.ClikgateMessages.setEnabled(false));
    expect(count(tree, PLACE_VIEW)).toBe(0);
    // Off: the host says that messages may not show over the app, and nothing else
    expect(app.native!.attachOverlays).toHaveBeenCalledTimes(i + 1);
    expect(app.native!.detachOverlays).toHaveBeenCalledTimes(i + 1);
    renderer.act(() => app.api.ClikgateMessages.setEnabled(true));
    expect(count(tree, PLACE_VIEW)).toBe(1);
    // On again: the place is back, and the host tells the add-on once more
    expect(app.native!.attachOverlays).toHaveBeenCalledTimes(i + 2);
  }
  renderer.act(() => tree.unmount());
  nothingLeft(app);
});

it('2,000 custom actions, half of them failing in the app’s own handler', async () => {
  let ran = 0;
  const app = await launchConfigured(
    {},
    {
      actions: {
        works: () => {
          ran++;
        },
        fails: () => {
          throw new Error('the app’s own bug');
        },
      },
    }
  );
  jest.spyOn(console, 'error').mockImplementation(() => {});
  for (let i = 0; i < 1000; i++) {
    app.emitAction({ key: 'works', values: { n: String(i) } });
    app.emitAction({ key: 'fails', values: {} });
  }
  expect(ran).toBe(1000);
  expect(app.native!.actionFailed).toHaveBeenCalledTimes(1000);
  expect(app.guard.breakerOpen()).toBe(false);
  expect(app.api.ClikgateMessages.status().on).toBe(true);
  // One line for the failing step, however often it failed
  expect(app.lines()).toHaveLength(1);
});

describe('the breaker', () => {
  it('three failures within ten minutes open it; spread further apart they never do', async () => {
    let now = 1_000_000;
    const slow = await launchConfigured();
    slow.guard.setHarnessForTests(null, () => now);
    for (let i = 0; i < 12; i++) {
      slow.emitAction('not an event');
      now += 5 * 60 * 1000 + 1;
    }
    expect(slow.guard.failureCount()).toBe(12);
    expect(slow.guard.breakerOpen()).toBe(false);
    jest.restoreAllMocks();

    const fast = await launchConfigured();
    fast.guard.setHarnessForTests(null, () => now);
    fast.emitAction('not an event');
    now += 4 * 60 * 1000;
    fast.emitAction('not an event');
    expect(fast.guard.breakerOpen()).toBe(false);
    now += 5 * 60 * 1000;
    fast.emitAction('not an event');
    expect(fast.guard.breakerOpen()).toBe(true);
    expect(fast.api.ClikgateMessages.status()).toEqual({
      on: false,
      reason: 'circuit_open',
    });
    expect(fast.lines().at(-1)).toContain('three failures in ten minutes');
  });

  it('stays open for the run of the app, and a new start begins clean', async () => {
    const app = await launchConfigured();
    for (let i = 0; i < 3; i++) app.emitAction(null);
    expect(app.guard.breakerOpen()).toBe(true);
    await app.api.ClikgateMessages.configure({ signingKeys: KEYS });
    expect(app.api.ClikgateMessages.status().reason).toBe('circuit_open');
    jest.restoreAllMocks();
    const next = await launchConfigured();
    expect(next.api.ClikgateMessages.status()).toEqual({
      on: true,
      reason: null,
    });
    expect(next.native!.setEnabled).not.toHaveBeenCalled();
  });

  it('off means off: the native add-on is switched off too, and nothing switches it on again in that run', async () => {
    const app = await launchConfigured();
    expect(app.native!.setEnabled).not.toHaveBeenCalled();
    for (let i = 0; i < 3; i++) app.emitAction(null);
    expect(app.guard.breakerOpen()).toBe(true);
    expect(app.native!.setEnabled.mock.calls).toEqual([[false]]);
    expect(app.lines().at(-1)).toContain(
      'In-app messages are off until the app starts again'
    );
    // Not the app's own switch
    app.api.ClikgateMessages.setEnabled(true);
    app.api.ClikgateMessages.setEnabled(false);
    app.api.ClikgateMessages.setEnabled(true);
    expect(app.api.ClikgateMessages.isEnabled()).toBe(true);
    expect(
      app.native!.setEnabled.mock.calls.every((call) => call[0] === false)
    ).toBe(true);
    // Nor a second configure: the native add-on is told it is switched off
    await app.api.ClikgateMessages.configure({ signingKeys: KEYS });
    expect(
      (app.native!.configure.mock.calls.at(-1)![0] as { enabled: boolean })
        .enabled
    ).toBe(false);
    expect(app.api.ClikgateMessages.status()).toEqual({
      on: false,
      reason: 'circuit_open',
    });
    // More failures say nothing more to it
    const calls = app.native!.setEnabled.mock.calls.length;
    for (let i = 0; i < 5; i++) app.emitAction(null);
    expect(app.native!.setEnabled.mock.calls).toHaveLength(calls);
  });

  it('open before configure: the native add-on is started switched off', async () => {
    const app = launch();
    for (let i = 0; i < 3; i++) {
      app.guard.failed('native.call', new Error('injected'));
    }
    expect(app.guard.breakerOpen()).toBe(true);
    await expect(
      app.api.ClikgateMessages.configure({ signingKeys: KEYS })
    ).resolves.toBe(false);
    expect(
      (app.native!.configure.mock.calls.at(-1)![0] as { enabled: boolean })
        .enabled
    ).toBe(false);
    expect(app.api.ClikgateMessages.status().reason).toBe('circuit_open');
  });
});
