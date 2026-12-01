/**
 * A page of the app, opened by a message's button. On Android the native add-on hands the page to
 * the Clikgate SDK itself. On iOS it hands the path to this package, which gives it to the app's
 * `Clikgate.onDeepLink` listeners exactly as they hear it on Android. Nothing is looked up and
 * nothing is opened here.
 */
import { MATCH_TYPE, SDK_DEEP_LINK_EVENT } from '../internal/paths';
import { KEYS, type App, launchConfigured } from './harness';

afterEach(() => {
  jest.restoreAllMocks();
});

/** The Clikgate SDK's own JavaScript, as it is in this repository: its event name and its hub. */
function clikgateSdk() {
  const native = require('../../../react-native/src/native') as {
    DEEP_LINK_EVENT: string;
  };
  const hub = require('../../../react-native/src/deepLinkHub') as {
    DeepLinkHub: new (
      subscribe: (handler: (event: unknown) => void) => (() => void) | null
    ) => {
      start(): void;
      addListener(listener: (link: unknown) => void): () => void;
      dispose(): void;
    };
  };
  return {
    DEEP_LINK_EVENT: native.DEEP_LINK_EVENT,
    DeepLinkHub: hub.DeepLinkHub,
  };
}

/** A hub that listens the way the Clikgate SDK's does: to the device event of that name. */
function sdkHub() {
  const RN = require('react-native');
  const { DEEP_LINK_EVENT, DeepLinkHub } = clikgateSdk();
  return new DeepLinkHub((handler) => {
    const subscription = RN.DeviceEventEmitter.addListener(
      DEEP_LINK_EVENT,
      handler
    );
    return () => subscription.remove();
  });
}

const ios = (config: Record<string, unknown> = {}): Promise<App> =>
  launchConfigured({ platform: 'ios' }, config);

describe('on iOS', () => {
  it('listens for app pages from the start, beside custom actions', async () => {
    const app = await ios();
    expect(app.native!.addListener.mock.calls).toEqual([
      ['ClikgateMessagesAction'],
      ['ClikgateMessagesPath'],
    ]);
    // Once, however often configure runs
    await app.api.ClikgateMessages.configure({ signingKeys: KEYS });
    expect(app.native!.addListener).toHaveBeenCalledTimes(2);
  });

  it('a page reaches the app’s Clikgate.onDeepLink listener as a deep link with that path and the link’s values', async () => {
    const app = await ios();
    const hub = sdkHub();
    const heard: unknown[] = [];
    hub.addListener((link) => heard.push(link));
    app.emitPath({
      path: '/wallet/fund?amount=5000',
      data: { amount: '5000' },
    });
    expect(heard).toEqual([
      {
        url: null,
        path: '/wallet/fund?amount=5000',
        data: { amount: '5000' },
        isDeferred: false,
        clickId: null,
        matchType: 'in_app_message',
        link: null,
        referral: null,
        blockMessage: null,
      },
    ]);
    hub.dispose();
    expect(app.guard.failureCount()).toBe(0);
    expect(app.lines()).toEqual([]);
  });

  it('a page that comes before the app listens waits in the Clikgate SDK, as any deep link does', async () => {
    const app = await ios();
    const hub = sdkHub();
    // Clikgate.configure has run (the hub listens); the app's own listener comes later
    hub.start();
    app.emitPath({ path: '/offers', data: {} });
    const heard: unknown[] = [];
    hub.addListener((link) => heard.push(link));
    await Promise.resolve();
    expect(heard).toHaveLength(1);
    expect((heard[0] as { path: string }).path).toBe('/offers');
    hub.dispose();
  });

  it('uses the Clikgate SDK’s own event name, and the kind the native Android add-on gives such a link', () => {
    expect(SDK_DEEP_LINK_EVENT).toBe(clikgateSdk().DEEP_LINK_EVENT);
    expect(MATCH_TYPE).toBe('in_app_message');
  });

  it('values that are not text are left out; nothing else is added', async () => {
    const app = await ios();
    const RN = require('react-native');
    const heard: Array<{ data: unknown }> = [];
    const subscription = RN.DeviceEventEmitter.addListener(
      SDK_DEEP_LINK_EVENT,
      (event: { data: unknown }) => heard.push(event)
    );
    app.emitPath({
      path: '/product/42',
      data: { id: '42', n: 7, deep: { a: 1 }, long: 'x'.repeat(4001) },
      url: 'https://example.com/',
      clickId: 'clk_1',
      referral: { programId: 'p' },
    });
    expect(heard).toHaveLength(1);
    expect(heard[0]).toEqual({
      url: null,
      path: '/product/42',
      data: { id: '42' },
      isDeferred: false,
      clickId: null,
      matchType: 'in_app_message',
      link: null,
      referral: null,
      blockMessage: null,
    });
    subscription.remove();
  });

  it('an event that is not a path is dropped, counted against this package, and reaches nobody', async () => {
    const app = await ios();
    const RN = require('react-native');
    const heard: unknown[] = [];
    const subscription = RN.DeviceEventEmitter.addListener(
      SDK_DEEP_LINK_EVENT,
      (event: unknown) => heard.push(event)
    );
    const odd = [
      null,
      'path',
      {},
      { path: 7 },
      { path: 'wallet' },
      { path: '//evil.example/x' },
      { path: 'https://example.com/x' },
      { path: `/${'x'.repeat(2001)}` },
    ];
    for (const event of odd.slice(0, 2)) app.emitPath(event);
    expect(heard).toEqual([]);
    expect(app.guard.failureCount()).toBe(2);
    subscription.remove();
    jest.restoreAllMocks();
    // Each kind, in a run of its own (three of them would open the breaker)
    for (const event of odd.slice(2)) {
      const next = await ios();
      const seen: unknown[] = [];
      const sub = RN.DeviceEventEmitter.addListener(
        SDK_DEEP_LINK_EVENT,
        (e: unknown) => seen.push(e)
      );
      next.emitPath(event);
      expect([event, seen]).toEqual([event, []]);
      expect(next.guard.failureCount()).toBe(1);
      sub.remove();
      jest.restoreAllMocks();
    }
  });

  it('with nothing listening for deep links, one line says what is missing and nothing fails', async () => {
    const app = await ios();
    app.emitPath({ path: '/wallet', data: {} });
    app.emitPath({ path: '/offers', data: {} });
    expect(
      app
        .lines()
        .filter((line) => line.includes('nothing listens for deep links'))
    ).toHaveLength(1);
    expect(app.guard.failureCount()).toBe(0);
    expect(app.api.ClikgateMessages.status().on).toBe(true);
  });
});

describe('on Android', () => {
  it('the native add-on hands pages to the Clikgate SDK itself: this package doesn’t listen for them', async () => {
    const app = await launchConfigured({ platform: 'android' });
    expect(app.native!.addListener.mock.calls).toEqual([
      ['ClikgateMessagesAction'],
    ]);
    const RN = require('react-native');
    const heard: unknown[] = [];
    const subscription = RN.DeviceEventEmitter.addListener(
      SDK_DEEP_LINK_EVENT,
      (event: unknown) => heard.push(event)
    );
    app.emitPath({ path: '/wallet', data: {} });
    expect(heard).toEqual([]);
    expect(app.guard.failureCount()).toBe(0);
    subscription.remove();
  });
});
