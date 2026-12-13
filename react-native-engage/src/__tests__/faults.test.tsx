/**
 * Fault injection. One whole life of in-app messages in an app is run again and again, each time
 * with one guarded step broken (it throws, or its promise rejects), then with each call of the
 * native module broken (it throws, rejects or answers nonsense). Whatever is broken:
 *
 *   - nothing escapes into the app: no call throws, no promise rejects, no render fails;
 *   - the app's own screen is whole at every moment;
 *   - the next start of the app works as if nothing had happened.
 *
 * The first test fails for any guarded step in the list that the life never reaches: a new
 * guarded step isn't done until this life goes through it.
 */
import type { ReactTestRenderer } from 'react-test-renderer';

import { GUARD_SITES, type GuardSite } from '../internal/guard';
import {
  type App,
  type FakeNative,
  KEYS,
  PLACE_VIEW,
  createNative,
  heightEvent,
  launch,
} from './harness';

afterEach(() => {
  jest.useRealTimers();
  jest.restoreAllMocks();
});

class InjectedFault extends Error {
  override name = 'InjectedFault';
}

interface Life {
  app: App;
  /** The room the place had when a message was in it (null: the place wasn't there). */
  roomWithMessage: number | null;
  handled: number;
  /** How often the app's function for its values was asked. */
  asked: number;
}

function screenIsWhole(tree: ReactTestRenderer): void {
  const shown = JSON.stringify(tree.toJSON());
  expect(shown).toContain('above');
  expect(shown).toContain('below');
}

/**
 * One life: the app starts, says a few things early, shows a screen with a place and the overlay
 * host, starts in-app messages, a message comes and goes, a button runs a custom action, the
 * native add-on asks for the app's own values, the language and the screen change, the test tools are used, the app switches messages off and on,
 * and the screen closes. Nothing here catches anything: an exception anywhere fails the test.
 */
async function live(app: App, before?: (app: App) => void): Promise<Life> {
  jest.useFakeTimers();
  const { React, renderer } = app;
  const { ClikgateMessages, ClikgatePlace, ClikgateOverlayHost } = app.api;
  const { Text, View } = require('react-native');
  let handled = 0;
  let asked = 0;
  before?.(app);

  ClikgateMessages.setScreen('home');
  ClikgateMessages.setTheme({ colors: { primary: '#0B5FFF' } });
  ClikgateMessages.setLanguage('en-NG');
  ClikgateMessages.registerAction('open_kyc', () => {
    handled++;
  });
  ClikgateMessages.registerPaths(['/wallet/fund']);
  ClikgateMessages.setDebugLogEnabled(true);
  ClikgateMessages.setLocalVariables([
    { name: 'first_name', description: 'Customer first name' },
    { name: 'balance' },
  ]);
  ClikgateMessages.onMessageValues(async (needed) => {
    asked++;
    return needed.includes('first_name') ? { first_name: 'Ada' } : {};
  });
  ClikgateMessages.status();

  let tree!: ReactTestRenderer;
  renderer.act(() => {
    tree = renderer.create(
      React.createElement(
        View,
        null,
        React.createElement(Text, null, 'above'),
        React.createElement(ClikgatePlace, {
          name: 'home_top',
          style: { margin: 8 },
        }),
        React.createElement(Text, null, 'below'),
        React.createElement(ClikgateOverlayHost)
      )
    );
  });
  screenIsWhole(tree);

  await renderer.act(async () => {
    const started = await ClikgateMessages.configure({
      signingKeys: KEYS,
      languages: ['en-NG', 'yo'],
      language: 'en-NG',
      actions: { show_offer: () => {} },
      paths: ['/offers'],
    });
    expect(typeof started).toBe('boolean');
  });
  screenIsWhole(tree);

  const place = () =>
    tree.root.findAll((node) => (node.type as unknown) === PLACE_VIEW)[0];
  const say = (event: unknown) => {
    const view = place();
    if (view === undefined) return;
    renderer.act(() =>
      (view.props.onPlaceHeight as (e: unknown) => void)(event)
    );
  };

  // A message arrives, in a short move
  say(heightEvent(120, true));
  renderer.act(() => {
    jest.advanceTimersByTime(400);
  });
  screenIsWhole(tree);
  const view = place();
  const roomWithMessage =
    view === undefined
      ? null
      : (require('react-native').StyleSheet.flatten(view.props.style)
          .height as number);

  // A button runs a custom action
  renderer.act(() =>
    app.emitAction({ key: 'open_kyc', values: { step: 'bvn' } })
  );

  // A message that uses the app's own variables is about to be drawn
  await renderer.act(async () => {
    app.emitValues({ ask: 1, needed: ['first_name', 'balance'] });
    await app.settle();
  });

  // The app goes on
  renderer.act(() => {
    ClikgateMessages.setLocalVariables([{ name: 'first_name' }]);
    ClikgateMessages.onMessageValues(null);
    ClikgateMessages.onMessageValues(() => ({ first_name: 'Ada' }));
    ClikgateMessages.setLanguage('yo');
    ClikgateMessages.setTheme({ appearance: 'dark', cornerRadius: 16 });
    ClikgateMessages.setScreen('wallet');
    ClikgateMessages.registerAction('rate_us', () => {});
    ClikgateMessages.registerPaths(['/rate']);
    ClikgateMessages.clearCache();
    ClikgateMessages.setDebugLogEnabled(false);
  });
  await renderer.act(async () => {
    expect(typeof (await ClikgateMessages.pair('ABC123'))).toBe('boolean');
    expect(Array.isArray(await ClikgateMessages.checkSetup())).toBe(true);
  });
  // The phone's time as a preview phone ends
  renderer.act(() => {
    expect(ClikgateMessages.unpair()).toBeUndefined();
  });
  expect(typeof ClikgateMessages.status().on).toBe('boolean');
  expect(typeof ClikgateMessages.isEnabled()).toBe('boolean');
  screenIsWhole(tree);

  // The app's own switch, off and on again
  renderer.act(() => ClikgateMessages.setEnabled(false));
  screenIsWhole(tree);
  renderer.act(() => ClikgateMessages.setEnabled(true));
  screenIsWhole(tree);

  // The message leaves, and the screen closes
  say(heightEvent(64, false));
  say(heightEvent(0, true));
  renderer.act(() => {
    jest.advanceTimersByTime(400);
  });
  screenIsWhole(tree);
  renderer.act(() => tree.unmount());
  renderer.act(() => {
    jest.advanceTimersByTime(1000);
  });
  jest.useRealTimers();
  return { app, roomWithMessage, handled, asked };
}

/** The life as it goes when nothing is wrong. */
async function healthy(): Promise<void> {
  const life = await live(launch());
  expect(life.roomWithMessage).toBe(120);
  expect(life.handled).toBe(1);
  expect(life.asked).toBe(1);
  expect(life.app.guard.failureCount()).toBe(0);
  expect(life.app.lines()).toEqual([]);
  jest.restoreAllMocks();
}

describe('the life the faults are injected into', () => {
  it('goes through every guarded step in the list', async () => {
    const reached = new Set<GuardSite>();
    const life = await live(launch(), (app) =>
      app.guard.setHarnessForTests({
        enter: (site) => {
          reached.add(site);
        },
        settle: (_site, value) => value,
      })
    );
    expect(GUARD_SITES.filter((site) => !reached.has(site))).toEqual([]);
    expect(life.roomWithMessage).toBe(120);
    expect(life.handled).toBe(1);
    expect(life.app.guard.failureCount()).toBe(0);
  });

  it('is healthy without faults', healthy);
});

describe('a guarded step that throws', () => {
  it.each(GUARD_SITES.map((site) => [site]))(
    '%s: nothing reaches the app, and the next start is healthy',
    async (site) => {
      jest.spyOn(console, 'error').mockImplementation(() => {});
      let hits = 0;
      const life = await live(launch(), (app) =>
        app.guard.setHarnessForTests({
          enter: (entered) => {
            if (entered !== site) return;
            hits++;
            throw new InjectedFault('injected');
          },
          settle: (_site, value) => value,
        })
      );
      expect(hits).toBeGreaterThan(0);
      // Every failure was recorded, and by name only
      expect(life.app.guard.failureCount()).toBeGreaterThanOrEqual(1);
      for (const line of life.app.lines()) {
        expect(line).not.toContain('injected');
      }
      jest.restoreAllMocks();
      await healthy();
    }
  );
});

describe('a guarded step whose promise rejects', () => {
  const ASYNC: GuardSite[] = [
    'api.configure',
    'api.pair',
    'api.checkSetup',
    'native.call',
  ];
  it.each(ASYNC.map((site) => [site]))(
    '%s: the promise the app holds still resolves',
    async (site) => {
      jest.spyOn(console, 'error').mockImplementation(() => {});
      let hits = 0;
      const life = await live(launch(), (app) =>
        app.guard.setHarnessForTests({
          enter: () => {},
          settle: (entered, value) => {
            if (entered !== site) return value;
            hits++;
            // The real answer is dropped: the step fails instead
            value.then(
              () => {},
              () => {}
            );
            return Promise.reject(new InjectedFault('injected'));
          },
        })
      );
      expect(hits).toBeGreaterThan(0);
      expect(life.app.guard.failureCount()).toBeGreaterThanOrEqual(1);
      jest.restoreAllMocks();
      await healthy();
    }
  );
});

describe('a native module that is broken', () => {
  const METHODS = Object.keys(createNative()) as Array<keyof FakeNative>;
  const BREAKS: Array<[string, () => unknown]> = [
    [
      'throws',
      () => {
        throw new InjectedFault('injected');
      },
    ],
    ['rejects', () => Promise.reject(new InjectedFault('injected'))],
    ['answers nonsense', () => ({ ok: 'maybe', steps: 7, bridge: 'one' })],
    ['answers nothing', () => undefined],
    ['never answers', () => new Promise(() => {})],
  ];

  it.each(
    METHODS.flatMap((method) =>
      BREAKS.filter(
        // A configure that never answers leaves the app waiting on a promise it awaits by choice
        ([how]) =>
          !(
            how === 'never answers' &&
            ['configure', 'pair', 'checkSetup'].includes(method)
          )
      ).map(([how, run]) => [method, how, run] as const)
    )
  )('%s %s: nothing reaches the app', async (method, _how, run) => {
    jest.spyOn(console, 'error').mockImplementation(() => {});
    const unhandled = jest.fn();
    process.on('unhandledRejection', unhandled);
    try {
      const native = createNative({ [method]: jest.fn(run) });
      await live(launch({ native }));
      await new Promise((resolve) => setImmediate(resolve));
      expect(unhandled).not.toHaveBeenCalled();
    } finally {
      process.off('unhandledRejection', unhandled);
    }
    jest.restoreAllMocks();
    await healthy();
  });

  it('a start that never answers leaves everything off, and nothing else waits for it', async () => {
    const native = createNative({
      configure: jest.fn(() => new Promise<object>(() => {})),
    });
    const app = launch({ native });
    const starting = app.api.ClikgateMessages.configure({ signingKeys: KEYS });
    expect(starting).toBeInstanceOf(Promise);
    await Promise.resolve();
    expect(app.api.ClikgateMessages.status()).toEqual({
      on: false,
      reason: 'not_configured',
    });
    app.api.ClikgateMessages.setScreen('home');
    await expect(app.api.ClikgateMessages.pair('ABC123')).resolves.toBe(false);
    await expect(app.api.ClikgateMessages.checkSetup()).resolves.toEqual([
      { name: 'engage_started', passed: false },
    ]);
  });
});

describe('a native place view or an overlay call that is broken', () => {
  const Throwing = () => {
    throw new InjectedFault('injected');
  };
  // The overlay host has no view: what can be broken for it is its one call into the native
  // module (each way of breaking that call alone is in the list above)
  const throwingOverlays = () =>
    createNative({
      attachOverlays: jest.fn(() => {
        throw new InjectedFault('injected');
      }),
    });
  const withoutOverlays = (instead?: unknown) => {
    const native = createNative() as Record<string, unknown>;
    if (instead === undefined) delete native.attachOverlays;
    else native.attachOverlays = instead;
    return native as unknown as FakeNative;
  };

  it.each([
    ['the place view throws when drawn', () => ({ placeView: Throwing })],
    ['the overlay call throws', () => ({ native: throwingOverlays() })],
    ['both throw', () => ({ placeView: Throwing, native: throwingOverlays() })],
    ['the place view is missing', () => ({ placeView: null })],
    [
      'the overlay call is missing (native code from before it existed)',
      () => ({ native: withoutOverlays() }),
    ],
    [
      'the view is not a component and the call is not a function at all',
      () => ({ placeView: 42, native: withoutOverlays({}) }),
    ],
  ])(
    '%s: the screen is whole and the next start is healthy',
    async (_name, options) => {
      jest.spyOn(console, 'error').mockImplementation(() => {});
      const life = await live(launch(options()));
      // Whatever was broken stayed inside this package
      expect(typeof life.app.api.ClikgateMessages.status().on).toBe('boolean');
      jest.restoreAllMocks();
      await healthy();
    }
  );
});

describe('React asks a component where it is in the code', () => {
  it('a component called without props shows nothing and is not a failure', () => {
    const app = launch();
    expect(
      (app.api.ClikgatePlace as (props?: unknown) => unknown)(undefined)
    ).toBeNull();
    expect(
      (app.api.ClikgatePlace as (props?: unknown) => unknown)(null)
    ).toBeNull();
    expect(() => app.api.ClikgateOverlayHost()).not.toThrow();
    expect(app.guard.failureCount()).toBe(0);
  });
});
