/**
 * Custom actions: a message's button names a key, the native add-on sends it over, and the app's
 * own handler runs. The handler is the app's code: nothing it does can harm in-app messages, and
 * nothing in-app messages do around it can harm the app.
 */
import { KEYS, createNative, launch, launchConfigured } from './harness';

afterEach(() => {
  jest.restoreAllMocks();
});

describe('registering', () => {
  it('tells the native add-on the keys, with the start or right away after it', async () => {
    const app = launch();
    const { ClikgateMessages } = app.api;
    ClikgateMessages.registerAction('open_kyc', () => {});
    expect(app.native!.registerActions).not.toHaveBeenCalled();
    await ClikgateMessages.configure({
      signingKeys: KEYS,
      actions: { show_offer: () => {} },
    });
    expect(
      (app.native!.configure.mock.calls[0]![0] as { actions: string[] }).actions
    ).toEqual(['open_kyc', 'show_offer']);
    ClikgateMessages.registerAction('rate_us', () => {});
    expect(app.native!.registerActions).toHaveBeenLastCalledWith([
      'open_kyc',
      'show_offer',
      'rate_us',
    ]);
  });

  it('takes only keys of lowercase letters, digits and _, starting with a letter, up to 60 characters', async () => {
    const app = await launchConfigured();
    const { ClikgateMessages } = app.api;
    for (const bad of [
      '',
      'Open_kyc',
      '1open',
      '_open',
      'open-kyc',
      'open kyc',
      'open.kyc',
      'a'.repeat(61),
      'ópen',
      null,
      7,
      {},
    ]) {
      ClikgateMessages.registerAction(bad as never, () => {});
    }
    ClikgateMessages.registerAction('ok', 'not a function' as never);
    expect(app.native!.registerActions).not.toHaveBeenCalled();
    ClikgateMessages.registerAction('a'.repeat(60), () => {});
    expect(app.native!.registerActions).toHaveBeenCalledTimes(1);
  });

  it('keeps at most 200 actions', async () => {
    const app = await launchConfigured();
    for (let i = 0; i < 250; i++) {
      app.api.ClikgateMessages.registerAction(`action_${i}`, () => {});
    }
    const last = app.native!.registerActions.mock.calls.at(-1)![0] as string[];
    expect(last).toHaveLength(200);
    expect(app.native!.registerActions).toHaveBeenCalledTimes(200);
  });
});

describe('a button asks for an action', () => {
  it('the handler runs once, with the values the message gives, as text', async () => {
    const handler = jest.fn();
    const app = await launchConfigured({}, { actions: { open_kyc: handler } });
    app.emitAction({
      key: 'open_kyc',
      values: {
        step: 'bvn',
        amount: '5000',
        nested: { no: 1 },
        n: 5,
        flag: true,
        nothing: null,
      },
    });
    expect(handler).toHaveBeenCalledTimes(1);
    expect(handler).toHaveBeenCalledWith({ step: 'bvn', amount: '5000' });
    expect(app.native!.actionFailed).not.toHaveBeenCalled();
    expect(app.guard.failureCount()).toBe(0);
  });

  it('values that are missing or odd give the handler an empty map', async () => {
    const handler = jest.fn();
    const app = await launchConfigured({}, { actions: { open_kyc: handler } });
    for (const values of [undefined, null, 'x', 7, []]) {
      app.emitAction({ key: 'open_kyc', values });
    }
    expect(handler.mock.calls).toEqual([[{}], [{}], [{}], [{}], [{}]]);
  });

  it('the handler registered last for a key is the one that runs', async () => {
    const first = jest.fn();
    const second = jest.fn();
    const app = await launchConfigured({}, { actions: { open_kyc: first } });
    app.api.ClikgateMessages.registerAction('open_kyc', second);
    app.emitAction({ key: 'open_kyc', values: {} });
    expect(first).not.toHaveBeenCalled();
    expect(second).toHaveBeenCalledTimes(1);
  });

  it('a handler that throws: the tap is reported as failed, the developer sees the error, nothing else happens', async () => {
    const mistake = new TypeError('navigation is undefined');
    const handler = jest.fn(() => {
      throw mistake;
    });
    const app = await launchConfigured({}, { actions: { open_kyc: handler } });
    const shown = jest.spyOn(console, 'error').mockImplementation(() => {});
    expect(() => app.emitAction({ key: 'open_kyc', values: {} })).not.toThrow();
    expect(app.native!.actionFailed).toHaveBeenCalledWith('open_kyc');
    // The developer's own error, as it was thrown
    expect(shown).toHaveBeenCalledWith(mistake);
    // The line this package writes names the step and the kind of error, never its message
    expect(app.lines()).toEqual([
      '[Clikgate Engage] in-app messages: step action.handler failed (TypeError).',
    ]);
    // It runs again at the next tap
    app.emitAction({ key: 'open_kyc', values: {} });
    expect(handler).toHaveBeenCalledTimes(2);
  });

  it('the app’s own handler failing, however often, never switches in-app messages off', async () => {
    const app = await launchConfigured(
      {},
      {
        actions: {
          open_kyc: () => {
            throw new Error('mine');
          },
        },
      }
    );
    jest.spyOn(console, 'error').mockImplementation(() => {});
    for (let i = 0; i < 20; i++)
      app.emitAction({ key: 'open_kyc', values: {} });
    expect(app.native!.actionFailed).toHaveBeenCalledTimes(20);
    expect(app.guard.breakerOpen()).toBe(false);
    expect(app.api.ClikgateMessages.status()).toEqual({
      on: true,
      reason: null,
    });
  });

  it('a handler whose promise rejects is a failed tap too, and no rejection is left unhandled', async () => {
    const mistake = new Error('later');
    const app = await launchConfigured(
      {},
      { actions: { open_kyc: () => Promise.reject(mistake) } }
    );
    const shown = jest.spyOn(console, 'error').mockImplementation(() => {});
    app.emitAction({ key: 'open_kyc', values: {} });
    await Promise.resolve();
    await Promise.resolve();
    expect(app.native!.actionFailed).toHaveBeenCalledWith('open_kyc');
    expect(shown).toHaveBeenCalledWith(mistake);
    expect(app.guard.breakerOpen()).toBe(false);
  });

  it('a key without a handler (registered by an earlier run of the JavaScript) is reported as failed', async () => {
    const app = await launchConfigured();
    app.emitAction({ key: 'open_kyc', values: {} });
    expect(app.native!.actionFailed).toHaveBeenCalledWith('open_kyc');
    expect(app.guard.failureCount()).toBe(0);
  });

  it('an event that is not one is dropped, counted against this package, and never reaches a handler', async () => {
    const handler = jest.fn();
    const app = await launchConfigured({}, { actions: { open_kyc: handler } });
    for (const event of [
      null,
      undefined,
      'open_kyc',
      7,
      {},
      { key: 5 },
      { key: 'Open Kyc' },
    ]) {
      expect(() => app.emitAction(event)).not.toThrow();
    }
    expect(handler).not.toHaveBeenCalled();
    expect(app.native!.actionFailed).not.toHaveBeenCalled();
    expect(app.guard.failureCount()).toBe(7);
    expect(app.guard.breakerOpen()).toBe(true);
  });

  it('a native module that fails while a failed tap is reported changes nothing for the app', async () => {
    const native = createNative({
      actionFailed: jest.fn(() => {
        throw new Error('native');
      }),
    });
    const app = await launchConfigured({ native });
    expect(() =>
      app.emitAction({ key: 'never_registered', values: {} })
    ).not.toThrow();
  });
});

describe('listening', () => {
  it('starts with configure, once, however often configure and registerAction are called', async () => {
    const app = launch();
    expect(app.actionListeners()).toBe(0);
    for (let i = 0; i < 5; i++) {
      await app.api.ClikgateMessages.configure({ signingKeys: KEYS });
      app.api.ClikgateMessages.registerAction('open_kyc', () => {});
    }
    expect(app.actionListeners()).toBe(1);
  });

  it('after a reload of the JavaScript the new run listens and the old handlers are gone', async () => {
    const old = jest.fn();
    const before = await launchConfigured({}, { actions: { open_kyc: old } });
    expect(before.actionListeners()).toBe(1);
    jest.restoreAllMocks();
    const fresh = jest.fn();
    const after = await launchConfigured({}, { actions: { open_kyc: fresh } });
    after.emitAction({ key: 'open_kyc', values: {} });
    expect(fresh).toHaveBeenCalledTimes(1);
    expect(old).not.toHaveBeenCalled();
  });
});
