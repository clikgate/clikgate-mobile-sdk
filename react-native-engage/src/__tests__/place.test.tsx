/**
 * A place: the room the native place view asks for, and nothing else. Empty, it leaves nothing in
 * the layout. Whatever goes wrong, it shows nothing and the screen around it is as it was.
 */
import type { ReactTestInstance, ReactTestRenderer } from 'react-test-renderer';

import {
  type App,
  PLACE_VIEW,
  createNative,
  heightEvent,
  launch,
  launchConfigured,
} from './harness';

afterEach(() => {
  jest.useRealTimers();
  jest.restoreAllMocks();
});

/** A screen with something above and below the place, as an app has. */
function mount(
  app: App,
  props: Record<string, unknown> = { name: 'home_top' }
) {
  const { React, renderer } = app;
  const { Text, View } = require('react-native');
  let tree!: ReactTestRenderer;
  const screen = (placeProps: Record<string, unknown> | null) =>
    React.createElement(
      View,
      { testID: 'screen' },
      React.createElement(Text, null, 'above'),
      placeProps === null
        ? null
        : React.createElement(app.api.ClikgatePlace, placeProps as never),
      React.createElement(Text, null, 'below')
    );
  renderer.act(() => {
    tree = renderer.create(screen(props));
  });
  return {
    tree,
    update: (next: Record<string, unknown> | null) =>
      renderer.act(() => tree.update(screen(next))),
    unmount: () => renderer.act(() => tree.unmount()),
  };
}

function nativeViews(tree: ReactTestRenderer): ReactTestInstance[] {
  return tree.root.findAll((node) => (node.type as unknown) === PLACE_VIEW);
}

/** The container of a place: the parent of its native view. */
function container(tree: ReactTestRenderer): ReactTestInstance {
  let node = nativeViews(tree)[0]!.parent!;
  while (typeof node.type !== 'string') node = node.parent!;
  return node;
}

function flat(style: unknown): Record<string, unknown> {
  const { StyleSheet } = require('react-native');
  return (StyleSheet.flatten(style) ?? {}) as Record<string, unknown>;
}

function appIntact(tree: ReactTestRenderer): void {
  const shown = JSON.stringify(tree.toJSON());
  expect(shown).toContain('above');
  expect(shown).toContain('below');
}

function send(app: App, tree: ReactTestRenderer, event: unknown): void {
  const view = nativeViews(tree)[0]!;
  app.renderer.act(() => {
    (view.props.onPlaceHeight as (e: unknown) => void)(event);
  });
}

describe('an empty place', () => {
  it('hosts the native place view with its name, and takes no room at all', async () => {
    const app = await launchConfigured();
    const { tree, unmount } = mount(app, {
      name: 'home_top',
      style: {
        marginVertical: 12,
        marginHorizontal: 16,
        padding: 8,
        borderWidth: 1,
      },
    });
    const views = nativeViews(tree);
    expect(views).toHaveLength(1);
    expect(views[0]!.props.placeKey).toBe('home_top');
    expect(flat(views[0]!.props.style)).toMatchObject({
      height: 0,
      alignSelf: 'stretch',
    });
    const style = flat(container(tree).props.style);
    // No height, and nothing above or below it: no gap, no placeholder
    expect(style.height).toBe(0);
    expect(style).toMatchObject({
      marginTop: 0,
      marginBottom: 0,
      paddingTop: 0,
      paddingBottom: 0,
      borderTopWidth: 0,
      borderBottomWidth: 0,
      minHeight: 0,
      flexGrow: 0,
      overflow: 'hidden',
    });
    // Its width is the app's to decide, also while it is empty (the message is laid out for it)
    expect(style).toMatchObject({ marginHorizontal: 16 });
    appIntact(tree);
    unmount();
  });

  it('never grows with the app’s own height, flex or aspect ratio', async () => {
    const app = await launchConfigured();
    const { tree, unmount } = mount(app, {
      name: 'home_top',
      style: {
        height: 300,
        minHeight: 120,
        maxHeight: 50,
        flex: 1,
        flexGrow: 3,
        aspectRatio: 2,
      },
    });
    const style = flat(container(tree).props.style);
    expect(style.height).toBe(0);
    expect(style.minHeight).toBe(0);
    expect(style.maxHeight).toBeUndefined();
    expect(style.aspectRatio).toBeUndefined();
    expect(style.flexGrow).toBe(0);
    expect(style.flexShrink).toBe(0);
    unmount();
  });
});

describe('a message arrives', () => {
  it('without animation (reduced motion, animations off): the place has the height at once', async () => {
    const app = await launchConfigured();
    const { tree, unmount } = mount(app, {
      name: 'home_top',
      style: { marginVertical: 12 },
    });
    send(app, tree, heightEvent(96.5, false));
    const style = flat(container(tree).props.style);
    expect(style.height).toBe(96.5);
    // Its margins are back, and its shadow may reach past its edges
    expect(style.marginVertical).toBe(12);
    expect(style.marginTop).toBeUndefined();
    expect(style.overflow).toBe('visible');
    expect(flat(nativeViews(tree)[0]!.props.style).height).toBe(96.5);
    appIntact(tree);
    unmount();
  });

  it('with animation: it moves there in one short move, cut at its edge on the way, then rests', async () => {
    jest.useFakeTimers();
    const app = await launchConfigured({ platform: 'android' });
    const { tree, unmount } = mount(app);
    // React and React Native keep timers of their own; what counts is that the move leaves none
    const before = jest.getTimerCount();
    send(app, tree, heightEvent(120, true));
    // The native view has its room at once; the container is on its way and clips
    expect(flat(nativeViews(tree)[0]!.props.style).height).toBe(120);
    expect(flat(container(tree).props.style).overflow).toBe('hidden');
    expect(jest.getTimerCount()).toBeGreaterThan(before);
    app.renderer.act(() => {
      jest.advanceTimersByTime(100);
    });
    const midway = flat(container(tree).props.style).height as number;
    expect(midway).toBeGreaterThan(0);
    expect(midway).toBeLessThan(120);
    app.renderer.act(() => {
      jest.advanceTimersByTime(200);
    });
    const style = flat(container(tree).props.style);
    expect(style.height).toBe(120);
    expect(style.overflow).toBe('visible');
    expect(jest.getTimerCount()).toBe(before);
    unmount();
  });

  it('the same height again changes nothing; a new width’s height is taken', async () => {
    const app = await launchConfigured();
    const { tree, unmount } = mount(app);
    send(app, tree, heightEvent(80));
    const before = container(tree).props.style;
    send(app, tree, heightEvent(80));
    expect(container(tree).props.style).toBe(before);
    send(app, tree, heightEvent(64));
    expect(flat(container(tree).props.style).height).toBe(64);
    unmount();
  });

  it('the message goes (closed, paused, switched off remotely): the place is empty again, with no gap', async () => {
    jest.useFakeTimers();
    const app = await launchConfigured();
    const { tree, unmount } = mount(app, {
      name: 'home_top',
      style: { marginBottom: 12 },
    });
    send(app, tree, heightEvent(120, false));
    const before = jest.getTimerCount();
    send(app, tree, heightEvent(0, true));
    // On its way down the native view is already gone from the place
    expect(flat(nativeViews(tree)[0]!.props.style).height).toBe(0);
    app.renderer.act(() => {
      jest.advanceTimersByTime(400);
    });
    const style = flat(container(tree).props.style);
    expect(style.height).toBe(0);
    expect(style.marginBottom).toBe(0);
    expect(style.overflow).toBe('hidden');
    expect(jest.getTimerCount()).toBe(before);
    unmount();
  });

  it('a move cut short by the next one ends where the last one says', async () => {
    jest.useFakeTimers();
    const app = await launchConfigured();
    const { tree, unmount } = mount(app);
    const before = jest.getTimerCount();
    send(app, tree, heightEvent(120, true));
    app.renderer.act(() => {
      jest.advanceTimersByTime(60);
    });
    send(app, tree, heightEvent(0, true));
    app.renderer.act(() => {
      jest.advanceTimersByTime(60);
    });
    send(app, tree, heightEvent(200, true));
    app.renderer.act(() => {
      jest.advanceTimersByTime(500);
    });
    const style = flat(container(tree).props.style);
    expect(style.height).toBe(200);
    expect(style.overflow).toBe('visible');
    expect(jest.getTimerCount()).toBe(before);
    unmount();
  });
});

describe('names and screens', () => {
  it('a name that is not one shows nothing and creates nothing', async () => {
    const app = await launchConfigured();
    for (const name of [
      '',
      'Home',
      'home-top',
      '1home',
      'home top',
      'a'.repeat(61),
      null,
      7,
      undefined,
    ]) {
      const { tree, unmount } = mount(app, { name });
      expect(nativeViews(tree)).toHaveLength(0);
      appIntact(tree);
      unmount();
    }
    expect(app.guard.failureCount()).toBe(0);
  });

  it('a new name is a new place: the native view is made anew and starts empty', async () => {
    const app = await launchConfigured();
    const { tree, update, unmount } = mount(app, { name: 'home_top' });
    send(app, tree, heightEvent(120));
    expect(flat(container(tree).props.style).height).toBe(120);
    update({ name: 'wallet_card' });
    const view = nativeViews(tree)[0]!;
    expect(view.props.placeKey).toBe('wallet_card');
    // Nothing of the earlier place is left: no room, no margins
    expect(flat(view.props.style).height).toBe(0);
    expect(flat(container(tree).props.style).height).toBe(0);
    expect(flat(container(tree).props.style).overflow).toBe('hidden');
    unmount();
  });

  it('a place sits on the screen it names; one that names none gives the native add-on no screen', async () => {
    const app = await launchConfigured();
    app.api.ClikgateMessages.setScreen('offers');
    const named = mount(app, { name: 'home_top', screen: ' offers ' });
    expect(nativeViews(named.tree)[0]!.props.screenName).toBe('offers');
    named.unmount();
    app.renderer.act(() => app.api.ClikgateMessages.setScreen('home'));
    // A place that names no screen gives the native add-on none: the screen the app happens to
    // be on is never passed off as the place's own
    const unnamed = mount(app, { name: 'home_top' });
    expect(nativeViews(unnamed.tree)[0]!.props.screenName).toBeUndefined();
    // And it stays wherever it is mounted when the app moves on
    app.renderer.act(() => app.api.ClikgateMessages.setScreen('wallet'));
    expect(nativeViews(unnamed.tree)).toHaveLength(1);
    expect(nativeViews(unnamed.tree)[0]!.props.screenName).toBeUndefined();
    unnamed.unmount();
  });
});

describe('the app’s own style for a place', () => {
  it('a style that can’t be read is left out: the place is there without it, and it is never held against in-app messages', async () => {
    const app = await launchConfigured();
    jest.spyOn(console, 'error').mockImplementation(() => {});
    const unreadable = new Proxy(
      {},
      {
        ownKeys() {
          throw new TypeError('the app’s own mistake');
        },
        get() {
          throw new TypeError('the app’s own mistake');
        },
      }
    );
    for (let i = 0; i < 10; i++) {
      const { tree, unmount } = mount(app, {
        name: 'home_top',
        style: unreadable as never,
      });
      expect(nativeViews(tree)).toHaveLength(1);
      send(app, tree, heightEvent(80));
      expect(flat(container(tree).props.style).height).toBe(80);
      appIntact(tree);
      unmount();
    }
    // Ten of the app's own mistakes: counted, said once by name, and never a strike
    expect(app.guard.failureCount()).toBe(10);
    expect(app.guard.breakerOpen()).toBe(false);
    expect(app.api.ClikgateMessages.status()).toEqual({
      on: true,
      reason: null,
    });
    expect(
      app.lines().filter((line) => line.includes('place.style'))
    ).toHaveLength(1);
  });

  it('an array of styles and a style made with StyleSheet.create are read as one', async () => {
    const app = await launchConfigured();
    const { StyleSheet } = require('react-native');
    const sheet = StyleSheet.create({ a: { marginHorizontal: 16 } });
    const { tree, unmount } = mount(app, {
      name: 'home_top',
      style: [sheet.a, null, [{ marginBottom: 12 }], false] as never,
    });
    send(app, tree, heightEvent(80));
    expect(flat(container(tree).props.style)).toMatchObject({
      marginHorizontal: 16,
      marginBottom: 12,
      height: 80,
    });
    unmount();
    expect(app.guard.failureCount()).toBe(0);
  });
});

describe('a place that names its screen', () => {
  it('stays where it is while the app is on another screen: the native add-on holds it to its screen, and counts no view there', async () => {
    const app = await launchConfigured();
    app.api.ClikgateMessages.setScreen('home');
    const { tree, unmount } = mount(app, {
      name: 'home_top',
      screen: 'home',
      style: { marginBottom: 12 },
    });
    expect(nativeViews(tree)).toHaveLength(1);
    expect(nativeViews(tree)[0]!.props.screenName).toBe('home');
    send(app, tree, heightEvent(120));
    const before = nativeViews(tree)[0];
    // Another screen covers this one, and the app says so: nothing of the place is made again
    // (a place made again would be a new showing, and a second view when the person comes back)
    app.renderer.act(() => app.api.ClikgateMessages.setScreen('offers'));
    expect(nativeViews(tree)[0]).toBe(before);
    expect(nativeViews(tree)[0]!.props.screenName).toBe('home');
    expect(flat(container(tree).props.style).height).toBe(120);
    appIntact(tree);
    // The native add-on is told where the app is; whether the place counts is its to say
    expect(app.native!.setScreen.mock.calls.map((call) => call[0])).toEqual([
      'home',
      'offers',
    ]);
    app.renderer.act(() => app.api.ClikgateMessages.setScreen('home'));
    expect(nativeViews(tree)[0]).toBe(before);
    expect(flat(container(tree).props.style).height).toBe(120);
    unmount();
    expect(app.guard.failureCount()).toBe(0);
  });

  it('mounted while the app is on another screen, it is there with its own screen’s name', async () => {
    const app = await launchConfigured();
    app.api.ClikgateMessages.setScreen('home');
    const { tree, unmount } = mount(app, {
      name: 'offer_top',
      screen: 'offers',
    });
    expect(nativeViews(tree)).toHaveLength(1);
    expect(nativeViews(tree)[0]!.props.screenName).toBe('offers');
    appIntact(tree);
    unmount();
  });

  it('is there while the app has reported no screen at all', async () => {
    const app = await launchConfigured();
    const { tree, unmount } = mount(app, { name: 'home_top', screen: 'home' });
    expect(nativeViews(tree)).toHaveLength(1);
    expect(nativeViews(tree)[0]!.props.screenName).toBe('home');
    unmount();
  });

  it('a screen that is not a name is no screen: the place is one that names none', async () => {
    const app = await launchConfigured();
    app.api.ClikgateMessages.setScreen('home');
    for (const screen of ['', '   ', 'x'.repeat(101), 42, null, {}]) {
      const { tree, unmount } = mount(app, {
        name: 'home_top',
        screen: screen as never,
      });
      expect(nativeViews(tree)).toHaveLength(1);
      expect(nativeViews(tree)[0]!.props.screenName).toBeUndefined();
      unmount();
    }
  });

  it('a place that names none is never drawn again because the app moved on', async () => {
    const app = await launchConfigured();
    const { tree, unmount } = mount(app, { name: 'home_top' });
    send(app, tree, heightEvent(96));
    const before = nativeViews(tree)[0];
    for (const screen of ['home', 'offers', 'home', 'wallet']) {
      app.renderer.act(() => app.api.ClikgateMessages.setScreen(screen));
    }
    expect(nativeViews(tree)[0]).toBe(before);
    expect(nativeViews(tree)[0]!.props.screenName).toBeUndefined();
    expect(flat(container(tree).props.style).height).toBe(96);
    unmount();
  });

  it('the same screen said again and again is a new visit each time for the native add-on, and changes nothing for a place', async () => {
    const app = await launchConfigured();
    app.api.ClikgateMessages.setScreen('home');
    const { tree, unmount } = mount(app, { name: 'home_top', screen: 'home' });
    send(app, tree, heightEvent(96));
    const before = nativeViews(tree)[0];
    for (let i = 0; i < 20; i++) {
      app.renderer.act(() => app.api.ClikgateMessages.setScreen('home'));
    }
    expect(nativeViews(tree)[0]).toBe(before);
    expect(flat(container(tree).props.style).height).toBe(96);
    expect(
      app.native!.setScreen.mock.calls.filter((call) => call[0] === 'home')
    ).toHaveLength(21);
    unmount();
  });
});

describe('switching off and on', () => {
  it('before configure a place is nothing; when in-app messages start it appears by itself', async () => {
    const app = launch();
    const { tree, unmount } = mount(app);
    expect(nativeViews(tree)).toHaveLength(0);
    await app.renderer.act(async () => {
      await app.api.ClikgateMessages.configure({
        signingKeys: ['cgpk_live_x'],
      });
    });
    expect(nativeViews(tree)).toHaveLength(1);
    unmount();
  });

  it('setEnabled(false) removes the native view and the room at once; on again starts from empty', async () => {
    const app = await launchConfigured();
    const { tree, unmount } = mount(app, {
      name: 'home_top',
      style: { marginBottom: 12 },
    });
    send(app, tree, heightEvent(120));
    app.renderer.act(() => app.api.ClikgateMessages.setEnabled(false));
    expect(nativeViews(tree)).toHaveLength(0);
    expect(tree.root.findAllByProps({ testID: 'screen' })[0]).toBeDefined();
    appIntact(tree);
    app.renderer.act(() => app.api.ClikgateMessages.setEnabled(true));
    expect(nativeViews(tree)).toHaveLength(1);
    expect(flat(container(tree).props.style).height).toBe(0);
    unmount();
  });
});

describe('when something goes wrong', () => {
  it('a height that is not one: the place gives up, the native place is told, the screen is untouched', async () => {
    for (const bad of [NaN, Infinity, -1, 10001, '120', null, undefined, {}]) {
      const app = await launchConfigured();
      const { tree, unmount } = mount(app);
      send(app, tree, heightEvent(120));
      send(app, tree, heightEvent(bad));
      expect(nativeViews(tree)).toHaveLength(0);
      expect(app.native!.placeFailed).toHaveBeenCalledWith(
        'home_top',
        'render_failed'
      );
      appIntact(tree);
      expect(app.lines()).toEqual([
        '[Clikgate Engage] in-app messages: step place.height failed (RangeError).',
      ]);
      unmount();
      jest.restoreAllMocks();
    }
  });

  it('an event with nothing in it is handled the same way', async () => {
    for (const event of [undefined, null, {}, { nativeEvent: null }, 'x']) {
      const app = await launchConfigured();
      const { tree, unmount } = mount(app);
      send(app, tree, event);
      expect(nativeViews(tree)).toHaveLength(0);
      appIntact(tree);
      unmount();
      jest.restoreAllMocks();
    }
  });

  it('a native view that cannot be drawn: the place is nothing, the native place is told, the screen is untouched', async () => {
    const Broken = () => {
      throw new Error('Invariant Violation: no such native view');
    };
    const app = await launchConfigured({ placeView: Broken });
    jest.spyOn(console, 'error').mockImplementation(() => {});
    const { tree, unmount } = mount(app);
    expect(nativeViews(tree)).toHaveLength(0);
    appIntact(tree);
    expect(app.native!.placeFailed).toHaveBeenCalledWith(
      'home_top',
      'render_failed'
    );
    expect(app.guard.failureCount()).toBe(1);
    unmount();
  });

  it('a native view that is missing from the build: nothing, and no error', async () => {
    const app = await launchConfigured({ placeView: null });
    const { tree, unmount } = mount(app);
    expect(
      tree.root.findAll((n) => (n.type as unknown) === PLACE_VIEW)
    ).toHaveLength(0);
    appIntact(tree);
    unmount();
  });

  it('a native module that fails when told of a failure changes nothing for the screen', async () => {
    const native = createNative({
      placeFailed: jest.fn(() => {
        throw new Error('native');
      }),
    });
    const app = await launchConfigured({ native });
    const { tree, unmount } = mount(app);
    send(app, tree, heightEvent(NaN));
    appIntact(tree);
    unmount();
  });

  it('three failures in ten minutes: every place is off until the app starts again', async () => {
    const app = await launchConfigured();
    const first = mount(app, { name: 'home_top' });
    const second = mount(app, { name: 'wallet_card' });
    const third = mount(app, { name: 'offers_top' });
    const healthy = mount(app, { name: 'checkout_bottom' });
    send(app, healthy.tree, heightEvent(80));
    send(app, first.tree, heightEvent(NaN));
    send(app, second.tree, heightEvent(NaN));
    expect(nativeViews(healthy.tree)).toHaveLength(1);
    send(app, third.tree, heightEvent(NaN));
    expect(app.api.ClikgateMessages.status()).toEqual({
      on: false,
      reason: 'circuit_open',
    });
    expect(nativeViews(healthy.tree)).toHaveLength(0);
    appIntact(healthy.tree);
    // A place mounted afterwards stays nothing
    const late = mount(app, { name: 'late_place' });
    expect(nativeViews(late.tree)).toHaveLength(0);
    for (const m of [first, second, third, healthy, late]) m.unmount();
  });
});

describe('leaving the screen', () => {
  it('in the middle of a move: nothing keeps running and nothing is set afterwards', async () => {
    jest.useFakeTimers();
    const app = await launchConfigured();
    const errors = jest.spyOn(console, 'error').mockImplementation(() => {});
    const { tree, unmount } = mount(app);
    send(app, tree, heightEvent(120, true));
    app.renderer.act(() => {
      jest.advanceTimersByTime(50);
    });
    unmount();
    // No frame of the move is asked for any more
    const frames = jest.spyOn(globalThis, 'requestAnimationFrame');
    app.renderer.act(() => {
      jest.advanceTimersByTime(1000);
    });
    expect(frames).not.toHaveBeenCalled();
    expect(errors).not.toHaveBeenCalled();
    expect(app.guard.failureCount()).toBe(0);
  });

  it('a height that arrives after the place has gone is dropped without a sound', async () => {
    const app = await launchConfigured();
    const errors = jest.spyOn(console, 'error').mockImplementation(() => {});
    const { tree, unmount } = mount(app);
    const late = nativeViews(tree)[0]!.props.onPlaceHeight as (
      e: unknown
    ) => void;
    unmount();
    expect(() =>
      app.renderer.act(() => late(heightEvent(120, true)))
    ).not.toThrow();
    expect(errors).not.toHaveBeenCalled();
    expect(app.guard.failureCount()).toBe(0);
  });

  it('the place taken out of the screen leaves the screen as it was', async () => {
    const app = await launchConfigured();
    const { tree, update, unmount } = mount(app);
    send(app, tree, heightEvent(120));
    update(null);
    expect(nativeViews(tree)).toHaveLength(0);
    appIntact(tree);
    unmount();
  });
});
