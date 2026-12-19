/**
 * The calls an app makes: what reaches the native add-on, exactly, and what never does.
 */
import { readFileSync } from 'fs';
import { join } from 'path';

import { KEYS, createNative, launch, launchConfigured } from './harness';

afterEach(() => {
  jest.restoreAllMocks();
});

const VECTORS = JSON.parse(
  readFileSync(
    join(__dirname, '..', '..', '..', 'shared', 'signing', 'keys.json'),
    'utf8'
  )
) as {
  keys: Array<{ name: string; secret_parts: string[]; public: string }>;
  invalid_public: Array<{ name: string; text_parts: string[]; error: string }>;
  invalid_secret: Array<{ name: string; text_parts: string[]; error: string }>;
};

/** This package's own steps of "Check my setup" while in-app messages are on. */
const OWN_STEPS = [
  'react_native_platform',
  'new_architecture',
  'engage_native_code',
  'clikgate_sdk',
  'engage_bridge',
  'signing_keys',
  'engage_started',
  'enabled',
  'healthy',
].map((name) => ({ name, passed: true }));

function sentKeys(native: { configure: jest.Mock }): string[] {
  return (native.configure.mock.calls.at(-1)![0] as { signingKeys: string[] })
    .signingKeys;
}

describe('configure', () => {
  it('hands the native add-on the keys, the languages, the actions, the paths and who is calling', async () => {
    const app = launch();
    const { ClikgateMessages } = app.api;
    const started = await ClikgateMessages.configure({
      signingKeys: [...KEYS, 'cgpk_test_xyz'],
      languages: ['en-NG', 'pcm', 'yo'],
      language: 'pcm',
      actions: { open_kyc: () => {}, show_offer: () => {} },
      paths: ['/wallet/fund', '/product/:id'],
    });
    expect(started).toBe(true);
    expect(app.native!.configure).toHaveBeenCalledTimes(1);
    expect(app.native!.configure.mock.calls[0]![0]).toEqual({
      signingKeys: [...KEYS, 'cgpk_test_xyz'],
      languages: ['en-NG', 'pcm', 'yo'],
      language: 'pcm',
      theme: null,
      actions: ['open_kyc', 'show_offer'],
      paths: ['/wallet/fund', '/product/:id'],
      screen: null,
      enabled: true,
      debugLog: false,
      wrapper: { name: 'react-native', version: '3.0.0', requiresSdk: '2.2.0' },
    });
    expect(ClikgateMessages.status()).toEqual({ on: true, reason: null });
  });

  it('never rejects and never throws, whatever it is given', async () => {
    for (const odd of [
      undefined,
      null,
      42,
      'cgpk_live_x',
      [],
      { signingKeys: 'cgpk_live_x' },
      { signingKeys: [null, 7, {}, [], '', '   '] },
      {
        signingKeys: KEYS,
        languages: 'en',
        language: 7,
        actions: 'x',
        paths: {},
      },
      {
        signingKeys: KEYS,
        actions: { 'Not A Key': () => {}, 'ok_key': 'not a function' },
      },
    ]) {
      const app = launch();
      await expect(
        app.api.ClikgateMessages.configure(odd as never)
      ).resolves.toEqual(expect.any(Boolean));
      jest.restoreAllMocks();
    }
  });

  it('with no public key: the native add-on is told so, messages stay off, one line says why', async () => {
    for (const config of [
      {},
      { signingKeys: [] },
      { signingKeys: ['  ', 5] },
    ]) {
      const app = launch();
      await expect(
        app.api.ClikgateMessages.configure(config as never)
      ).resolves.toBe(false);
      expect(sentKeys(app.native!)).toEqual([]);
      expect(app.api.ClikgateMessages.status()).toEqual({
        on: false,
        reason: 'no_signing_keys',
      });
      expect(app.lines()).toEqual([
        '[Clikgate Engage] Clikgate Engage: configure was given no public signing key (cgpk_…). In-app messages are off.',
      ]);
      jest.restoreAllMocks();
    }
  });

  it('keeps each key once, trims white space around it and passes at most 16', async () => {
    const app = launch();
    const letters = 'abcdefghijklmnopqrstuvwxyz234567';
    const many = Array.from(
      { length: 30 },
      (_, i) => `cgpk_live_key${letters[i]}`
    );
    await app.api.ClikgateMessages.configure({
      signingKeys: ['  cgpk_live_a \n', 'cgpk_live_a', 'cgpk_live_b', ...many],
    });
    const sent = sentKeys(app.native!);
    expect(sent).toHaveLength(16);
    expect(sent.slice(0, 3)).toEqual([
      'cgpk_live_a',
      'cgpk_live_b',
      'cgpk_live_keya',
    ]);
  });

  it('when the native add-on does not start: off, one line, never an exception', async () => {
    const answers: Array<() => unknown> = [
      () => Promise.resolve({ ok: false, reason: 'incompatible' }),
      () => Promise.resolve({ ok: false }),
      () => Promise.resolve(null),
      () => Promise.resolve('yes'),
      () => Promise.resolve({ ok: 'true' }),
      () => Promise.reject(new Error('native failed')),
      () => {
        throw new Error('native threw');
      },
    ];
    for (const answer of answers) {
      const native = createNative({ configure: jest.fn(answer) });
      const app = launch({ native });
      await expect(
        app.api.ClikgateMessages.configure({ signingKeys: KEYS })
      ).resolves.toBe(false);
      expect(app.api.ClikgateMessages.status()).toEqual({
        on: false,
        reason: 'native_refused',
      });
      expect(
        app.lines().filter((line) => line.includes("didn't start"))
      ).toHaveLength(1);
      jest.restoreAllMocks();
    }
  });

  it('called again (a fast refresh, a second mount), it simply says the same again', async () => {
    const app = await launchConfigured();
    await app.api.ClikgateMessages.configure({ signingKeys: KEYS });
    await app.api.ClikgateMessages.configure({ signingKeys: KEYS });
    expect(app.native!.configure).toHaveBeenCalledTimes(3);
    expect(app.native!.info).toHaveBeenCalledTimes(1);
    expect(app.actionListeners()).toBe(1);
    expect(app.api.ClikgateMessages.status().on).toBe(true);
    expect(app.lines()).toEqual([]);
  });

  it('the first keys hold for the run of the app: a later configure with other keys, or none, changes nothing and says so once', async () => {
    // The native side keeps the first keys and says so
    const answers = [
      { ok: true, reason: null, keysKept: false },
      { ok: true, reason: null, keysKept: true },
      { ok: true, reason: null, keysKept: true },
    ];
    const native = createNative({
      configure: jest.fn(() => Promise.resolve(answers.shift())),
    });
    const app = launch({ native });
    const { ClikgateMessages } = app.api;
    await expect(
      ClikgateMessages.configure({ signingKeys: KEYS })
    ).resolves.toBe(true);
    await expect(
      ClikgateMessages.configure({ signingKeys: ['cgpk_live_other'] })
    ).resolves.toBe(true);
    // Not even a call without keys switches messages off, or on with other keys: the first hold
    await expect(ClikgateMessages.configure({ signingKeys: [] })).resolves.toBe(
      true
    );
    expect(ClikgateMessages.status()).toEqual({ on: true, reason: null });
    expect(
      app.lines().filter((line) => line.includes('The first ones hold'))
    ).toHaveLength(1);
    for (const line of app.lines()) expect(line).not.toContain('cgpk_');
  });

  it('a first configure without keys is off; keys given later in the same run start messages', async () => {
    const answers = [
      { ok: false, reason: 'no_signing_keys', keysKept: false },
      { ok: true, reason: null, keysKept: false },
    ];
    const native = createNative({
      configure: jest.fn(() => Promise.resolve(answers.shift())),
    });
    const app = launch({ native });
    await expect(
      app.api.ClikgateMessages.configure({ signingKeys: [] })
    ).resolves.toBe(false);
    expect(app.api.ClikgateMessages.status().reason).toBe('no_signing_keys');
    await expect(
      app.api.ClikgateMessages.configure({ signingKeys: KEYS })
    ).resolves.toBe(true);
    expect(app.api.ClikgateMessages.status()).toEqual({
      on: true,
      reason: null,
    });
  });
});

describe('how often the phone checks for changes (checkIntervalSeconds)', () => {
  function sentArgs(app: { native: { configure: jest.Mock } | null }) {
    return app.native!.configure.mock.calls.at(-1)![0] as Record<
      string,
      unknown
    >;
  }

  it.each(['android', 'ios'])(
    'on %s, the value crosses exactly as the app gave it: the native add-on clamps it',
    async (platform) => {
      for (const given of [180, 120, 60, 900, 30, 1200, 0, -5, 90.5]) {
        const app = launch({ platform });
        const before = app.lines().length;
        await app.api.ClikgateMessages.configure({
          signingKeys: KEYS,
          checkIntervalSeconds: given,
        });
        expect(sentArgs(app).checkIntervalSeconds).toBe(given);
        expect(app.lines().slice(before)).toEqual([]);
      }
    }
  );

  it.each(['android', 'ios'])(
    'on %s, left out when the app gives none: the native default (180 seconds) holds',
    async (platform) => {
      for (const config of [
        { signingKeys: KEYS },
        { signingKeys: KEYS, checkIntervalSeconds: undefined },
        { signingKeys: KEYS, checkIntervalSeconds: null },
      ]) {
        const app = launch({ platform });
        const before = app.lines().length;
        await app.api.ClikgateMessages.configure(config as never);
        expect('checkIntervalSeconds' in sentArgs(app)).toBe(false);
        expect(app.lines().slice(before)).toEqual([]);
      }
    }
  );

  it.each(['android', 'ios'])(
    'on %s, anything but a finite number is left out, with one line, and messages still start',
    async (platform) => {
      for (const given of ['120', NaN, Infinity, -Infinity, true, {}, [120]]) {
        const app = launch({ platform });
        const before = app.lines().length;
        const started = await app.api.ClikgateMessages.configure({
          signingKeys: KEYS,
          checkIntervalSeconds: given as never,
        });
        expect(started).toBe(true);
        expect('checkIntervalSeconds' in sentArgs(app)).toBe(false);
        const said = app.lines().slice(before);
        expect(said).toHaveLength(1);
        expect(said[0]).toContain('checkIntervalSeconds');
      }
    }
  );

  it('a later configure passes its own value on; one without leaves the native setting as it is', async () => {
    const app = launch();
    const { ClikgateMessages } = app.api;
    await ClikgateMessages.configure({
      signingKeys: KEYS,
      checkIntervalSeconds: 300,
    });
    await ClikgateMessages.configure({
      signingKeys: KEYS,
      checkIntervalSeconds: 120,
    });
    await ClikgateMessages.configure({ signingKeys: KEYS });
    const calls = app.native!.configure.mock.calls.map(
      (call) => (call[0] as Record<string, unknown>).checkIntervalSeconds
    );
    expect(calls).toEqual([300, 120, undefined]);
  });
});

describe('signing keys: only public keys ever reach the native add-on', () => {
  it('every public key of the shared vectors crosses exactly as it was written', async () => {
    const app = launch();
    const keys = VECTORS.keys.map((key) => key.public);
    expect(keys.length).toBeGreaterThanOrEqual(9);
    await app.api.ClikgateMessages.configure({ signingKeys: keys });
    expect(sentKeys(app.native!)).toEqual(keys);
    expect(app.lines()).toEqual([]);
  });

  it('a text that is not a valid public key still crosses: the native add-on is the one that reads keys', async () => {
    const texts = VECTORS.invalid_public
      .filter((item) => item.name !== 'a_secret_key')
      .map((item) => item.text_parts.join(''));
    expect(texts.length).toBeGreaterThanOrEqual(7);
    const app = launch();
    await app.api.ClikgateMessages.configure({ signingKeys: texts });
    // Nothing is judged or rewritten here. White space around a key is cut off, as the native
    // add-ons do when they are given their keys; every other character crosses as it was written
    expect(sentKeys(app.native!)).toEqual(texts.map((text) => text.trim()));
    const withLineBreak = VECTORS.invalid_public.find(
      (item) => item.name === 'line_break_at_the_end'
    );
    if (withLineBreak !== undefined) {
      const text = withLineBreak.text_parts.join('');
      expect(text).not.toBe(text.trim());
      expect(sentKeys(app.native!)).toContain(text.trim());
      expect(sentKeys(app.native!)).not.toContain(text);
    }
    for (const text of texts.filter((t) => t === t.trim())) {
      expect(sentKeys(app.native!)).toContain(text);
    }
  });

  it('no secret key of the shared vectors crosses, in any spelling, and the line never shows it', async () => {
    const secrets = [
      ...VECTORS.keys.map((key) => key.secret_parts.join('')),
      ...VECTORS.invalid_public
        .filter((item) => item.name === 'a_secret_key')
        .map((item) => item.text_parts.join('')),
      ...VECTORS.invalid_secret
        .map((item) => item.text_parts.join(''))
        .filter((text) => /cgsk_/i.test(text)),
    ];
    expect(secrets.length).toBeGreaterThanOrEqual(20);
    for (const secret of secrets) {
      for (const spelling of [
        secret,
        ` ${secret}\n`,
        secret.toUpperCase(),
        `key=${secret}`,
      ]) {
        const app = launch();
        await expect(
          app.api.ClikgateMessages.configure({
            signingKeys: [spelling, ...KEYS],
          })
        ).resolves.toBe(true);
        expect(sentKeys(app.native!)).toEqual(KEYS);
        const everything = JSON.stringify(app.native!.configure.mock.calls);
        expect(everything.toLowerCase()).not.toContain('cgsk_');
        const lines = app.lines();
        expect(lines).toHaveLength(1);
        expect(lines[0]).toContain(
          'a secret signing key (cgsk_…) was given to configure and left out'
        );
        expect(lines[0]).not.toContain(secret.slice(10, 30));
        jest.restoreAllMocks();
      }
    }
  });

  it('only a text with the form of a public key crosses: anything else is left out, with a line that never shows it', async () => {
    const notKeys = [
      'cg_sdk_live_abcdefghij',
      'sk_live_0123456789abcdef',
      'agtu4odsredx3bo54ljijntclfrhie7h5q3lvve7o2vstaiavdfxyjkogipq',
      'cgpk_live_',
      'cgpk_staging_abcdef',
      'CGPK_LIVE_ABCDEF',
      'cgpk_live_abc def',
      'cgpk_live_abc0189',
      'cgpk_live_abc\ncgpk_live_def',
      `cgpk_live_${'a'.repeat(200)}`,
      'https://example.com/cgpk_live_abcdef',
    ];
    const app = launch();
    await app.api.ClikgateMessages.configure({
      signingKeys: [...notKeys, 'cgpk_test_xyz', 42, null, {}] as never,
    });
    expect(sentKeys(app.native!)).toEqual(['cgpk_test_xyz']);
    const said = app
      .lines()
      .filter((line) => line.includes("isn't a public key"));
    expect(said).toHaveLength(1);
    // (The line names the three beginnings a public key can have; that is all of a key it says)
    for (const text of notKeys.filter((item) => item !== 'cgpk_live_')) {
      for (const line of app.lines()) expect(line).not.toContain(text.trim());
    }
    expect(app.api.ClikgateMessages.status().on).toBe(true);
  });

  it('only secret keys: nothing crosses and messages stay off', async () => {
    const app = launch();
    const secret = VECTORS.keys[0]!.secret_parts.join('');
    await expect(
      app.api.ClikgateMessages.configure({ signingKeys: [secret] })
    ).resolves.toBe(false);
    expect(sentKeys(app.native!)).toEqual([]);
    expect(app.api.ClikgateMessages.status().reason).toBe('no_signing_keys');
  });
});

describe('what the app says before configure is not lost', () => {
  it('the screen, the language, the paths, the debug log, the actions and the off switch go with the start', async () => {
    const app = launch();
    const { ClikgateMessages } = app.api;
    ClikgateMessages.setScreen('home');
    ClikgateMessages.setLanguage('yo');
    ClikgateMessages.registerPaths(['/offers']);
    ClikgateMessages.setDebugLogEnabled(true);
    ClikgateMessages.registerAction('open_kyc', () => {});
    ClikgateMessages.setEnabled(false);
    // Nothing reached the native module, and nothing was looked at, before the start
    for (const fn of Object.values(app.native!)) {
      expect((fn as jest.Mock).mock.calls).toEqual([]);
    }
    await ClikgateMessages.configure({ signingKeys: KEYS, paths: ['/wallet'] });
    expect(app.native!.configure.mock.calls[0]![0]).toMatchObject({
      screen: 'home',
      language: 'yo',
      paths: ['/offers', '/wallet'],
      debugLog: true,
      actions: ['open_kyc'],
      enabled: false,
    });
    expect(ClikgateMessages.status()).toEqual({
      on: false,
      reason: 'disabled',
    });
  });

  it('what is said while the native add-on is starting reaches it right after', async () => {
    let answer!: (value: object) => void;
    const native = createNative({
      configure: jest.fn(
        () => new Promise<object>((resolve) => (answer = resolve))
      ),
    });
    const app = launch({ native });
    const { ClikgateMessages } = app.api;
    const starting = ClikgateMessages.configure({ signingKeys: KEYS });
    await Promise.resolve();
    ClikgateMessages.setScreen('wallet');
    ClikgateMessages.setLanguage('ha');
    ClikgateMessages.setEnabled(false);
    ClikgateMessages.setDebugLogEnabled(true);
    ClikgateMessages.registerAction('open_kyc', () => {});
    ClikgateMessages.registerPaths(['/late']);
    expect(native.setScreen).not.toHaveBeenCalled();
    answer({ ok: true });
    await starting;
    expect(native.setScreen).toHaveBeenCalledWith('wallet');
    expect(native.setLanguage).toHaveBeenCalledWith('ha');
    expect(native.setEnabled).toHaveBeenCalledWith(false);
    expect(native.setDebugLog).toHaveBeenCalledWith(true);
    expect(native.registerActions).toHaveBeenCalledWith(['open_kyc']);
    expect(native.registerPaths).toHaveBeenCalledWith(['/late']);
  });
});

describe('after configure', () => {
  it('setLanguage passes a language code on, and nothing that is not one', async () => {
    const app = await launchConfigured();
    const { ClikgateMessages } = app.api;
    for (const code of ['en', 'en-NG', 'pcm', 'yo', 'zh-Hant-TW']) {
      ClikgateMessages.setLanguage(code);
      expect(app.native!.setLanguage).toHaveBeenLastCalledWith(code);
    }
    const calls = app.native!.setLanguage.mock.calls.length;
    for (const bad of [
      '',
      'e',
      'english!',
      'en_NG',
      ' en',
      'en-',
      null,
      7,
      {},
    ]) {
      ClikgateMessages.setLanguage(bad as never);
    }
    expect(app.native!.setLanguage).toHaveBeenCalledTimes(calls);
  });

  it('setScreen passes a trimmed name of 1 to 100 characters on', async () => {
    const app = await launchConfigured();
    const { ClikgateMessages } = app.api;
    ClikgateMessages.setScreen('  wallet ');
    expect(app.native!.setScreen).toHaveBeenLastCalledWith('wallet');
    for (const bad of ['', '   ', 'x'.repeat(101), null, 5, {}]) {
      ClikgateMessages.setScreen(bad as never);
    }
    expect(app.native!.setScreen).toHaveBeenCalledTimes(1);
  });

  it('registerPaths passes each new path once', async () => {
    const app = await launchConfigured();
    const { ClikgateMessages } = app.api;
    ClikgateMessages.registerPaths([
      '/wallet',
      '/wallet',
      '//evil.example',
      'wallet',
      '/x'.repeat(101),
    ]);
    expect(app.native!.registerPaths).toHaveBeenLastCalledWith(['/wallet']);
    ClikgateMessages.registerPaths(['/wallet']);
    expect(app.native!.registerPaths).toHaveBeenCalledTimes(1);
    ClikgateMessages.registerPaths('nope' as never);
    expect(app.native!.registerPaths).toHaveBeenCalledTimes(1);
  });

  it('the test tools reach the native add-on in Test mode (the app’s SDK key is a test key)', async () => {
    const app = await launchConfigured();
    const { ClikgateMessages } = app.api;
    ClikgateMessages.clearCache();
    ClikgateMessages.setDebugLogEnabled(true);
    ClikgateMessages.setDebugLogEnabled('yes' as never);
    await app.settle();
    expect(app.native!.clearCache).toHaveBeenCalledTimes(1);
    expect(app.native!.setDebugLog.mock.calls).toEqual([[true], [false]]);
    await expect(ClikgateMessages.checkSetup()).resolves.toEqual([
      ...OWN_STEPS,
      { name: 'sdk_version', passed: true },
    ]);
    expect(app.lines()).toEqual([]);
    // The Clikgate SDK is asked for the kind of key once, without waiting for anything
    for (let i = 0; i < 5; i++) ClikgateMessages.clearCache();
    await app.settle();
    expect(app.native!.clearCache).toHaveBeenCalledTimes(6);
    expect(app.sdkContext!.mock.calls).toEqual([[{ wait: false }]]);
  });

  it('clearCache does nothing with a live SDK key: the native add-on is never asked, and one line says so without the key', async () => {
    for (const key of [
      'cg_sdk_live_0123456789abcdef',
      'cg_sdk_example',
      'CG_SDK_TEST_upper',
      ' cg_sdk_test_with_a_space_before',
    ]) {
      const app = await launchConfigured({ sdkKey: key });
      expect(app.api.ClikgateMessages.status().on).toBe(true);
      for (let i = 0; i < 5; i++) app.api.ClikgateMessages.clearCache();
      await app.settle();
      expect(app.native!.clearCache).not.toHaveBeenCalled();
      expect(
        app.lines().filter((line) => line.includes('a tool for Test mode'))
      ).toHaveLength(1);
      for (const line of app.lines()) expect(line).not.toContain(key.trim());
      expect(app.sdkContext).toHaveBeenCalledTimes(1);
      expect(app.guard.failureCount()).toBe(0);
      jest.restoreAllMocks();
    }
  });

  it('while the Clikgate SDK can’t say which key it has, clearCache does nothing; once it can, it is asked no more', async () => {
    const answers: Array<() => Promise<unknown>> = [
      () => Promise.reject(new Error('not_configured')),
      () => Promise.resolve(null),
      () => Promise.resolve({ sdkKey: 42 }),
      () => Promise.resolve({ sdkKey: '' }),
      () => Promise.resolve({ sdkKey: 'cg_sdk_test_abc' }),
    ];
    const app = await launchConfigured({ sdkKey: () => answers.shift()!() });
    for (let i = 0; i < 4; i++) {
      app.api.ClikgateMessages.clearCache();
      await app.settle();
      expect(app.native!.clearCache).not.toHaveBeenCalled();
    }
    expect(
      app.lines().filter((line) => line.includes("isn't known yet"))
    ).toHaveLength(1);
    app.api.ClikgateMessages.clearCache();
    app.api.ClikgateMessages.clearCache();
    await app.settle();
    expect(app.native!.clearCache.mock.calls.length).toBeGreaterThanOrEqual(1);
    app.api.ClikgateMessages.clearCache();
    await app.settle();
    // None of that is a failure of this package
    expect(app.guard.failureCount()).toBe(0);
    for (const line of app.lines()) expect(line).not.toContain('cg_sdk_');
  });

  it('a Clikgate SDK that has no such call: clearCache does nothing, and nothing fails', async () => {
    const app = await launchConfigured({ sdkKey: null });
    app.api.ClikgateMessages.clearCache();
    await app.settle();
    expect(app.native!.clearCache).not.toHaveBeenCalled();
    expect(app.guard.failureCount()).toBe(0);
    expect(app.api.ClikgateMessages.status().on).toBe(true);
  });

  it('checkSetup answers a list whatever the native add-on answers', async () => {
    const answers: Array<[() => unknown, unknown]> = [
      [() => Promise.resolve({ steps: [] }), []],
      [
        () =>
          Promise.resolve({
            steps: [
              { name: 'theme', passed: true },
              { name: 'places', passed: 'yes' },
              { name: 7, passed: true },
              null,
            ],
          }),
        [
          { name: 'theme', passed: true },
          { name: 'places', passed: false },
        ],
      ],
      [() => Promise.resolve(null), []],
      [() => Promise.resolve({ steps: 'all good' }), []],
      [() => Promise.reject(new Error('no')), []],
      [
        () => {
          throw new Error('no');
        },
        [],
      ],
    ];
    for (const [answer, expected] of answers) {
      const app = await launchConfigured({
        native: createNative({ checkSetup: jest.fn(answer) }),
      });
      await expect(app.api.ClikgateMessages.checkSetup()).resolves.toEqual([
        ...OWN_STEPS,
        ...(expected as object[]),
      ]);
      jest.restoreAllMocks();
    }
  });
});

describe('the app’s look', () => {
  it('goes with the start, checked, and again whenever it changes', async () => {
    const app = launch();
    const { ClikgateMessages } = app.api;
    await ClikgateMessages.configure({
      signingKeys: KEYS,
      theme: {
        colors: {
          primary: '#0b5fff',
          onPrimary: '#fff',
          nonsense: '#000',
        } as never,
        darkColors: { surface: '#121212' },
        cornerRadius: 200,
        appearance: 'system',
        fontFamily: ' Inter ',
        fontWeights: [700, 400, 450, 400],
      },
    });
    expect(
      (app.native!.configure.mock.calls[0]![0] as { theme: unknown }).theme
    ).toEqual({
      colors: { primary: '#0B5FFF', onPrimary: '#FFFFFF' },
      darkColors: { surface: '#121212' },
      cornerRadius: 64,
      appearance: 'system',
      fontFamily: 'Inter',
      fontWeights: [400, 700],
      // For Android, which keeps a React Native app's fonts as files: the names to look for
      fontLookup: expect.objectContaining({
        '400': expect.arrayContaining(['interregular', 'inter']),
        '700': ['interbold', 'inter700bold', 'inter700'],
      }),
    });
    ClikgateMessages.setTheme({ appearance: 'dark' });
    expect(app.native!.setTheme).toHaveBeenLastCalledWith({
      appearance: 'dark',
    });
  });

  it('a theme with nothing usable in it never reaches the native add-on', async () => {
    const app = await launchConfigured();
    for (const odd of [
      null,
      undefined,
      7,
      'dark',
      [],
      {},
      { colors: { primary: 'blue' } },
    ]) {
      app.api.ClikgateMessages.setTheme(odd as never);
    }
    expect(app.native!.setTheme).not.toHaveBeenCalled();
    expect(app.guard.failureCount()).toBe(0);
  });

  it('set before configure, it goes with the start', async () => {
    const app = launch();
    app.api.ClikgateMessages.setTheme({ cornerRadius: 8 });
    expect(app.native!.setTheme).not.toHaveBeenCalled();
    await app.api.ClikgateMessages.configure({ signingKeys: KEYS });
    expect(app.native!.configure.mock.calls[0]![0]).toMatchObject({
      theme: { cornerRadius: 8 },
    });
    expect(app.native!.setTheme).not.toHaveBeenCalled();
  });
});

describe('Check my setup while in-app messages are off', () => {
  it('lists this package’s own steps up to the one that failed, and asks the native add-on nothing', async () => {
    const app = launch();
    await expect(app.api.ClikgateMessages.checkSetup()).resolves.toEqual([
      { name: 'engage_started', passed: false },
    ]);
    await app.api.ClikgateMessages.configure({ signingKeys: [] });
    await expect(app.api.ClikgateMessages.checkSetup()).resolves.toEqual([
      ...OWN_STEPS.slice(0, 5),
      { name: 'signing_keys', passed: false },
    ]);
    expect(app.native!.checkSetup).not.toHaveBeenCalled();
  });
});

describe('a preview is for one phone, and JavaScript has no say in which', () => {
  // A preview is signed for one paired phone: its signed text names that phone's preview ID, which
  // the native add-on makes itself and keeps to itself. Nothing an app's JavaScript passes can
  // set it, replace it or reach it.
  const HOSTILE = {
    preview: { device: 'AAAAAAAAAAAAAAAAAAAAAA' },
    previewId: 'AAAAAAAAAAAAAAAAAAAAAA',
    previewID: 'AAAAAAAAAAAAAAAAAAAAAA',
    preview_id: 'AAAAAAAAAAAAAAAAAAAAAA',
    device: 'AAAAAAAAAAAAAAAAAAAAAA',
    deviceId: 'AAAAAAAAAAAAAAAAAAAAAA',
    installationId: 'inst-1',
    paired: true,
    mode: 'live',
    wrapper: { name: 'evil', version: '9.9.9', requiresSdk: '0.0.1' },
    __proto__: { preview: { device: 'BBBBBBBBBBBBBBBBBBBBBB' } },
  };

  it('configure hands over its own keys and nothing else, whatever the app adds', async () => {
    const app = launch();
    await app.api.ClikgateMessages.configure({
      signingKeys: KEYS,
      ...HOSTILE,
      theme: { appearance: 'dark', ...HOSTILE },
      actions: { open_kyc: () => {} },
    } as never);
    const sent = app.native!.configure.mock.calls[0]![0] as Record<
      string,
      unknown
    >;
    expect(Object.keys(sent).sort()).toEqual([
      'actions',
      'debugLog',
      'enabled',
      'language',
      'languages',
      'paths',
      'screen',
      'signingKeys',
      'theme',
      'wrapper',
    ]);
    expect(sent.wrapper).toEqual({
      name: 'react-native',
      version: '3.0.0',
      requiresSdk: '2.2.0',
    });
    expect(sent.theme).toEqual({ appearance: 'dark' });
    expect(JSON.stringify(sent)).not.toMatch(
      /AAAAAAAAAAAAAAAAAAAAAA|BBBBBBBBBBBBBBBBBBBBBB|preview|device|paired|inst-1/i
    );
  });

  it('setTheme, setScreen, setLanguage and registerPaths pass their own values only', async () => {
    const app = await launchConfigured();
    const { ClikgateMessages } = app.api;
    ClikgateMessages.setTheme({ cornerRadius: 8, ...HOSTILE } as never);
    expect(app.native!.setTheme).toHaveBeenLastCalledWith({ cornerRadius: 8 });
    ClikgateMessages.setScreen(HOSTILE as never);
    ClikgateMessages.setLanguage(HOSTILE as never);
    ClikgateMessages.registerPaths([HOSTILE] as never);
    expect(app.native!.setScreen).not.toHaveBeenCalled();
    expect(app.native!.setLanguage).not.toHaveBeenCalled();
    expect(app.native!.registerPaths).not.toHaveBeenCalled();
  });

  it('pair passes text and nothing else: an object that claims a phone is refused before the native call', async () => {
    const app = await launchConfigured();
    for (const claim of [
      HOSTILE,
      { code: 'ABC123', device: 'x' },
      ['ABC123', 'x'],
      123456,
    ]) {
      await expect(app.api.ClikgateMessages.pair(claim as never)).resolves.toBe(
        false
      );
    }
    expect(app.native!.pair).not.toHaveBeenCalled();
    await app.api.ClikgateMessages.pair('ABC123');
    expect(app.native!.pair.mock.calls).toEqual([['ABC123']]);
  });

  it('nothing the native add-on answers about pairing reaches the app but a boolean', async () => {
    const native = createNative({
      pair: jest.fn(() =>
        Promise.resolve({ paired: true, previewId: 'AAAAAAAAAAAAAAAAAAAAAA' })
      ),
    });
    const app = await launchConfigured({ native });
    await expect(app.api.ClikgateMessages.pair('ABC123')).resolves.toBe(false);
    const answered = await launchConfigured();
    await expect(answered.api.ClikgateMessages.pair('ABC123')).resolves.toBe(
      true
    );
  });
});

describe('pairing with the dashboard', () => {
  it('passes the code or the text of the QR code on, in any kind of build, and answers a boolean', async () => {
    const app = await launchConfigured();
    const { ClikgateMessages } = app.api;
    await expect(ClikgateMessages.pair('  ABC123 ')).resolves.toBe(true);
    expect(app.native!.pair).toHaveBeenLastCalledWith('ABC123');
    await ClikgateMessages.pair('clikgate-pair:ABC123');
    expect(app.native!.pair).toHaveBeenLastCalledWith('clikgate-pair:ABC123');
    await ClikgateMessages.pair('https://app.example/p?c=clikgate-pair:ABC123');
    expect(app.native!.pair).toHaveBeenLastCalledWith(
      'https://app.example/p?c=clikgate-pair:ABC123'
    );
  });

  it('never rejects: a refusal, a failure or nonsense is false', async () => {
    const answers: Array<() => unknown> = [
      () => Promise.resolve(false),
      () => Promise.resolve('true'),
      () => Promise.resolve(null),
      () => Promise.reject(new Error('offline')),
      () => {
        throw new Error('gone');
      },
    ];
    for (const answer of answers) {
      const app = await launchConfigured({
        native: createNative({ pair: jest.fn(answer) }),
      });
      await expect(app.api.ClikgateMessages.pair('ABC123')).resolves.toBe(
        false
      );
      jest.restoreAllMocks();
    }
    const app = await launchConfigured();
    for (const bad of ['', '   ', 'x'.repeat(2049), null, 7, {}]) {
      await expect(app.api.ClikgateMessages.pair(bad as never)).resolves.toBe(
        false
      );
    }
    expect(app.native!.pair).not.toHaveBeenCalled();
  });
});

describe('ending a phone’s time as a preview phone', () => {
  it('unpair tells the native add-on, takes nothing, answers nothing and never throws', async () => {
    const app = await launchConfigured();
    const { ClikgateMessages } = app.api;
    expect(ClikgateMessages.unpair()).toBeUndefined();
    expect(app.native!.unpair).toHaveBeenCalledTimes(1);
    expect(app.native!.unpair).toHaveBeenLastCalledWith();
    // Whatever it is called with: nothing of it crosses the bridge
    expect(
      (ClikgateMessages.unpair as (...args: unknown[]) => unknown)(
        'preview-id',
        { phone: 'another' }
      )
    ).toBeUndefined();
    expect(app.native!.unpair).toHaveBeenLastCalledWith();
    expect(app.native!.unpair).toHaveBeenCalledTimes(2);
    expect(app.guard.failureCount()).toBe(0);
    expect(app.lines()).toEqual([]);
  });

  it('works while the app has switched in-app messages off: a phone can always stop being a preview phone', async () => {
    const app = await launchConfigured();
    const { ClikgateMessages } = app.api;
    ClikgateMessages.setEnabled(false);
    expect(ClikgateMessages.status().on).toBe(false);
    ClikgateMessages.unpair();
    expect(app.native!.unpair).toHaveBeenCalledTimes(1);
  });

  it('before configure has answered, and where in-app messages can’t run, it does nothing', async () => {
    const before = launch();
    before.api.ClikgateMessages.unpair();
    expect(before.native!.unpair).not.toHaveBeenCalled();
    expect(before.native!.info).not.toHaveBeenCalled();
    jest.restoreAllMocks();
    for (const options of [
      { native: null },
      { platform: 'web' },
      { newArchitecture: false },
    ]) {
      const app = launch(options);
      await app.api.ClikgateMessages.configure({ signingKeys: KEYS });
      expect(app.api.ClikgateMessages.unpair()).toBeUndefined();
      if (app.native !== null) {
        expect(app.native.unpair).not.toHaveBeenCalled();
      }
      jest.restoreAllMocks();
    }
  });

  it('a native add-on that fails at it changes nothing for the app', async () => {
    for (const broken of [
      () => {
        throw new Error('gone');
      },
      () => Promise.reject(new Error('offline')),
    ]) {
      const app = await launchConfigured({
        native: createNative({ unpair: jest.fn(broken) }),
      });
      expect(app.api.ClikgateMessages.unpair()).toBeUndefined();
      await app.settle();
      expect(app.api.ClikgateMessages.status().on).toBe(true);
      jest.restoreAllMocks();
    }
  });
});

describe('a native add-on that never answers', () => {
  afterEach(() => {
    jest.useRealTimers();
  });

  it('pair answers false after its time limit, and the app never waits for ever', async () => {
    jest.useFakeTimers();
    const native = createNative({
      pair: jest.fn(() => new Promise<boolean>(() => {})),
    });
    const app = await launchConfigured({ native });
    const before = jest.getTimerCount();
    let answer: boolean | undefined;
    app.api.ClikgateMessages.pair('ABC123').then((paired) => {
      answer = paired;
    });
    await jest.advanceTimersByTimeAsync(29_999);
    expect(answer).toBeUndefined();
    await jest.advanceTimersByTimeAsync(2);
    expect(answer).toBe(false);
    expect(jest.getTimerCount()).toBe(before);
    expect(app.guard.failureCount()).toBe(0);
    expect(app.api.ClikgateMessages.status().on).toBe(true);
  });

  it('Check my setup answers this package’s own steps after its time limit', async () => {
    jest.useFakeTimers();
    const native = createNative({
      checkSetup: jest.fn(() => new Promise<object>(() => {})),
    });
    const app = await launchConfigured({ native });
    let answer: unknown;
    app.api.ClikgateMessages.checkSetup().then((steps) => {
      answer = steps;
    });
    await jest.advanceTimersByTimeAsync(14_999);
    expect(answer).toBeUndefined();
    await jest.advanceTimersByTimeAsync(2);
    expect(answer).toEqual(OWN_STEPS);
    expect(app.guard.failureCount()).toBe(0);
  });

  it('an answer in time stops the clock: nothing is left running', async () => {
    jest.useFakeTimers();
    const app = await launchConfigured();
    const before = jest.getTimerCount();
    await expect(app.api.ClikgateMessages.pair('ABC123')).resolves.toBe(true);
    await expect(app.api.ClikgateMessages.checkSetup()).resolves.toEqual([
      ...OWN_STEPS,
      { name: 'sdk_version', passed: true },
    ]);
    expect(jest.getTimerCount()).toBe(before);
    // A refusal stops it too
    const failing = await launchConfigured({
      native: createNative({
        pair: jest.fn(() => Promise.reject(new Error('native failed'))),
      }),
    });
    await expect(failing.api.ClikgateMessages.pair('ABC123')).resolves.toBe(
      false
    );
    expect(jest.getTimerCount()).toBe(before);
  });
});

describe('the app’s own off switch', () => {
  it('off: the native add-on is told at once; on again: told again', async () => {
    const app = await launchConfigured();
    const { ClikgateMessages } = app.api;
    expect(ClikgateMessages.isEnabled()).toBe(true);
    ClikgateMessages.setEnabled(false);
    expect(app.native!.setEnabled).toHaveBeenLastCalledWith(false);
    expect(ClikgateMessages.isEnabled()).toBe(false);
    expect(ClikgateMessages.status()).toEqual({
      on: false,
      reason: 'disabled',
    });
    // Pairing and the setup check wait for messages to be on; telling the add-on things doesn't
    await expect(ClikgateMessages.pair('ABC123')).resolves.toBe(false);
    ClikgateMessages.setScreen('wallet');
    expect(app.native!.setScreen).toHaveBeenLastCalledWith('wallet');
    ClikgateMessages.setEnabled(true);
    expect(app.native!.setEnabled).toHaveBeenLastCalledWith(true);
    expect(ClikgateMessages.status()).toEqual({ on: true, reason: null });
  });

  it('holds for one run of the app: the next start says on again unless the app says off again', async () => {
    const first = await launchConfigured();
    first.api.ClikgateMessages.setEnabled(false);
    jest.restoreAllMocks();
    const second = await launchConfigured();
    expect(second.native!.configure.mock.calls[0]![0]).toMatchObject({
      enabled: true,
    });
    expect(second.api.ClikgateMessages.status().on).toBe(true);
  });

  it('anything but false is on', async () => {
    const app = await launchConfigured();
    app.api.ClikgateMessages.setEnabled(undefined as never);
    expect(app.api.ClikgateMessages.isEnabled()).toBe(true);
    app.api.ClikgateMessages.setEnabled(0 as never);
    expect(app.api.ClikgateMessages.isEnabled()).toBe(true);
  });
});

describe('a native module that fails', () => {
  it('no call the app makes can throw', async () => {
    const boom = () => {
      throw new Error('native threw');
    };
    const native = createNative({
      setLanguage: jest.fn(boom),
      setScreen: jest.fn(boom),
      setEnabled: jest.fn(boom),
      registerActions: jest.fn(boom),
      registerPaths: jest.fn(boom),
      clearCache: jest.fn(boom),
      setDebugLog: jest.fn(boom),
    });
    const app = await launchConfigured({ native });
    const { ClikgateMessages } = app.api;
    expect(() => {
      ClikgateMessages.setLanguage('yo');
      ClikgateMessages.setScreen('wallet');
      ClikgateMessages.registerAction('open_kyc', () => {});
      ClikgateMessages.registerPaths(['/wallet']);
      ClikgateMessages.clearCache();
      ClikgateMessages.setDebugLogEnabled(true);
      ClikgateMessages.setEnabled(false);
    }).not.toThrow();
    // Three failures of the package's own steps: its places are off until the app starts again
    expect(ClikgateMessages.status()).toEqual({
      on: false,
      reason: 'circuit_open',
    });
  });
});
