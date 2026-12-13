/**
 * The app's own variables. `setLocalVariables` hands the native add-on names and descriptions,
 * never a value. `onMessageValues` keeps the app's function; the native add-on asks through an
 * event when a message that uses a variable is about to be drawn, and every question gets exactly
 * one answer back, with what the function gave as text for the names asked or with nothing. The
 * function is the app's own code: whatever it does, nothing reaches the app and nothing is held
 * against in-app messages. A value goes to the native add-on on the phone and nowhere else.
 */
import { MOST_WAITING } from '../internal/values';
import {
  type App,
  KEYS,
  createNative,
  launch,
  launchConfigured,
} from './harness';

afterEach(() => {
  jest.useRealTimers();
  jest.restoreAllMocks();
});

const VARIABLES = [
  { name: 'first_name', description: 'Customer first name' },
  { name: 'balance', description: 'Wallet balance, like ₦12,400' },
  { name: 'tier' },
];

/** What the native add-on was answered, question by question. */
function answers(app: App): Array<[number, Record<string, string>]> {
  return app.native!.answerValues.mock.calls.map(
    (call) => [call[0], call[1]] as [number, Record<string, string>]
  );
}

/** Starts in-app messages in an app that named its variables and gave `values` for them. */
async function withValues(values: unknown): Promise<App> {
  const app = launch();
  app.api.Engage.setLocalVariables(VARIABLES);
  app.api.Engage.onMessageValues(values as never);
  await app.api.ClikgateMessages.configure({ signingKeys: KEYS });
  return app;
}

describe('the two calls', () => {
  it('Engage is ClikgateMessages under the name the guides use', () => {
    const app = launch();
    expect(app.api.Engage).toBe(app.api.ClikgateMessages);
    expect(typeof app.api.Engage.setLocalVariables).toBe('function');
    expect(typeof app.api.Engage.onMessageValues).toBe('function');
  });

  it("both calls' documentation starts with what is shared and what stays on the phone", () => {
    const { readFileSync } = require('fs');
    const { join } = require('path');
    const source: string = readFileSync(
      join(__dirname, '..', 'ClikgateMessages.ts'),
      'utf8'
    );
    for (const call of ['setLocalVariables(', 'onMessageValues(']) {
      const at = source.indexOf(`\n  ${call}`);
      expect(at).toBeGreaterThan(0);
      const comment = source.slice(source.lastIndexOf('/**', at), at);
      expect(comment.replace(/\s*\n\s*\*\s?/g, ' ')).toMatch(
        /^\/\*\* Names are shared with Clikgate; values stay on this device and are never sent to Clikgate\./
      );
    }
  });
});

describe('setLocalVariables', () => {
  it('named before configure, the names and descriptions go with the start, before the keys wake the add-on', async () => {
    const app = launch();
    app.api.Engage.setLocalVariables(VARIABLES);
    expect(app.native!.setLocalVariables).not.toHaveBeenCalled();
    expect(app.native!.info).not.toHaveBeenCalled();
    await app.api.ClikgateMessages.configure({ signingKeys: KEYS });
    const sent = app.native!.configure.mock.calls[0]![0] as Record<
      string,
      unknown
    >;
    expect(sent.variables).toEqual(['first_name', 'balance', 'tier']);
    expect(sent.descriptions).toEqual([
      'Customer first name',
      'Wallet balance, like ₦12,400',
      '',
    ]);
    // Said once: not again after the start
    expect(app.native!.setLocalVariables).not.toHaveBeenCalled();
  });

  it('an app that names no variable sends nothing about variables or values', async () => {
    const app = await launchConfigured();
    const sent = app.native!.configure.mock.calls[0]![0] as object;
    expect(Object.keys(sent)).not.toContain('variables');
    expect(Object.keys(sent)).not.toContain('descriptions');
    expect(Object.keys(sent)).not.toContain('values');
    expect(app.native!.setLocalVariables).not.toHaveBeenCalled();
    expect(app.native!.setValuesSource).not.toHaveBeenCalled();
    expect(app.valuesListeners()).toBe(0);
  });

  it('named after the start, they are handed over at once; a later call replaces the list', async () => {
    const app = await launchConfigured();
    app.api.Engage.setLocalVariables(VARIABLES);
    app.api.Engage.setLocalVariables([{ name: 'tier', description: ' Tier ' }]);
    expect(app.native!.setLocalVariables.mock.calls).toEqual([
      [
        ['first_name', 'balance', 'tier'],
        ['Customer first name', 'Wallet balance, like ₦12,400', ''],
      ],
      [['tier'], ['Tier']],
    ]);
  });

  it('named while the add-on was starting, they reach it when it has started', async () => {
    let started!: (answer: object) => void;
    const native = createNative({
      configure: jest.fn(
        () => new Promise<object>((resolve) => (started = resolve))
      ),
    });
    const app = launch({ native });
    const starting = app.api.ClikgateMessages.configure({ signingKeys: KEYS });
    await Promise.resolve();
    app.api.Engage.setLocalVariables(VARIABLES);
    app.api.Engage.onMessageValues(() => ({}));
    started({ ok: true, reason: null, keysKept: false });
    await starting;
    expect(native.setLocalVariables).toHaveBeenCalledTimes(1);
    expect(native.setValuesSource.mock.calls).toEqual([[true]]);
    expect(app.valuesListeners()).toBe(1);
  });

  it('only what has the form of a name crosses, each once, 200 at most; the line for the developer shows no name', async () => {
    const app = await launchConfigured();
    const many = Array.from({ length: 250 }, (_, i) => ({ name: `v${i}` }));
    app.api.Engage.setLocalVariables([
      { name: 'first_name' },
      { name: 'first_name', description: 'again' },
      { name: '1st' },
      { name: 'has space' },
      { name: 'x'.repeat(41) },
      { name: '' },
      { name: 42 },
      null,
      'balance',
      { description: 'no name' },
      ...many,
    ] as never);
    const [names, descriptions] = app.native!.setLocalVariables.mock.calls[0]!;
    expect(names).toHaveLength(200);
    expect(descriptions).toHaveLength(200);
    expect(names.slice(0, 3)).toEqual(['first_name', 'v0', 'v1']);
    for (const name of names)
      expect(name).toMatch(/^[A-Za-z][A-Za-z0-9_]{0,39}$/);
    const lines = app
      .lines()
      .filter((line) => line.includes('setLocalVariables'));
    expect(lines).toHaveLength(1);
    for (const bad of ['1st', 'has space', 'xxxx']) {
      expect(lines[0]).not.toContain(bad);
    }
  });

  it('a description is trimmed and cut to 200 characters; one that isn’t text is none', async () => {
    const app = await launchConfigured();
    app.api.Engage.setLocalVariables([
      { name: 'a', description: `  ${'d'.repeat(300)}  ` },
      { name: 'b', description: 7 },
      { name: 'c', description: null },
    ] as never);
    const [, descriptions] = app.native!.setLocalVariables.mock.calls[0]!;
    expect(descriptions).toEqual(['d'.repeat(200), '', '']);
  });

  it.each([[undefined], [null], ['first_name'], [{ name: 'first_name' }], [7]])(
    'something that isn’t a list (%p) changes nothing and throws nothing',
    async (given) => {
      const app = await launchConfigured();
      expect(() =>
        app.api.Engage.setLocalVariables(given as never)
      ).not.toThrow();
      expect(app.native!.setLocalVariables).not.toHaveBeenCalled();
      expect(app.guard.failureCount()).toBe(0);
    }
  );

  it('an empty list is a list: the add-on is told the app has none any more', async () => {
    const app = await launchConfigured();
    app.api.Engage.setLocalVariables(VARIABLES);
    app.api.Engage.setLocalVariables([]);
    expect(app.native!.setLocalVariables.mock.calls[1]).toEqual([[], []]);
  });
});

describe('onMessageValues', () => {
  it('given before configure: JavaScript listens first, then the start says there is a function to ask', async () => {
    const app = launch();
    const listeningAtStart: number[] = [];
    app.native!.configure.mockImplementation(() => {
      listeningAtStart.push(app.valuesListeners());
      return Promise.resolve({ ok: true, reason: null, keysKept: false });
    });
    app.api.Engage.onMessageValues(() => ({}));
    expect(app.valuesListeners()).toBe(0);
    await app.api.ClikgateMessages.configure({ signingKeys: KEYS });
    expect(listeningAtStart).toEqual([1]);
    const sent = app.native!.configure.mock.calls[0]![0] as Record<
      string,
      unknown
    >;
    expect(sent.values).toBe(true);
    expect(app.native!.setValuesSource).not.toHaveBeenCalled();
    expect(app.native!.addListener.mock.calls).toContainEqual([
      'ClikgateMessagesValues',
    ]);
  });

  it('given after the start: JavaScript listens first, then the add-on hears of it, once', async () => {
    const app = await launchConfigured();
    const listening: number[] = [];
    app.native!.setValuesSource.mockImplementation(() => {
      listening.push(app.valuesListeners());
    });
    app.api.Engage.onMessageValues(() => ({}));
    app.api.Engage.onMessageValues(() => ({ first_name: 'Ada' }));
    expect(app.native!.setValuesSource.mock.calls).toEqual([[true]]);
    expect(listening).toEqual([1]);
    expect(app.valuesListeners()).toBe(1);
  });

  it('null takes the function away: the add-on hears that there is none, and a question that still comes is answered with nothing', async () => {
    const values = jest.fn(() => ({ first_name: 'Ada' }));
    const app = await withValues(values);
    app.api.Engage.onMessageValues(null);
    expect(app.native!.setValuesSource.mock.calls).toEqual([[false]]);
    app.emitValues({ ask: 4, needed: ['first_name'] });
    expect(values).not.toHaveBeenCalled();
    expect(answers(app)).toEqual([[4, {}]]);
  });

  it.each([[42], ['text'], [{}], [undefined]])(
    'something that isn’t a function (%p) is no function',
    async (given) => {
      const app = await launchConfigured();
      expect(() =>
        app.api.Engage.onMessageValues(given as never)
      ).not.toThrow();
      expect(app.native!.setValuesSource).not.toHaveBeenCalled();
      expect(app.valuesListeners()).toBe(0);
    }
  );
});

describe('a question from the native add-on', () => {
  it('the function is asked for the names the message uses and nothing else, and its answer goes back by name', async () => {
    const values = jest.fn((_needed: readonly string[]) => ({
      first_name: 'Ada',
      balance: '₦12,400',
    }));
    const app = await withValues(values);
    app.emitValues({ ask: 1, needed: ['first_name', 'balance'] });
    await app.settle();
    expect(values).toHaveBeenCalledTimes(1);
    expect(values.mock.calls[0]![0]).toEqual(['first_name', 'balance']);
    expect(answers(app)).toEqual([
      [1, { first_name: 'Ada', balance: '₦12,400' }],
    ]);
  });

  it('it is never asked before a question comes: not at configure, not when it is given', async () => {
    const values = jest.fn(() => ({}));
    const app = await withValues(values);
    app.api.Engage.onMessageValues(values);
    app.api.Engage.setLocalVariables(VARIABLES);
    await app.settle();
    expect(values).not.toHaveBeenCalled();
    expect(app.native!.answerValues).not.toHaveBeenCalled();
  });

  it('an async function is waited for, and the question is answered when it answers', async () => {
    let give!: (answer: object) => void;
    const app = await withValues(
      () => new Promise<object>((resolve) => (give = resolve))
    );
    app.emitValues({ ask: 2, needed: ['balance'] });
    await app.settle();
    expect(app.native!.answerValues).not.toHaveBeenCalled();
    give({ balance: '₦500' });
    await app.settle();
    expect(answers(app)).toEqual([[2, { balance: '₦500' }]]);
  });

  it('values are matched by name: a name that wasn’t asked for never crosses, whatever the function returns', async () => {
    const app = await withValues(() => ({
      first_name: 'Ada',
      balance: '₦12,400',
      pin: '1234',
      tier: 'Gold',
    }));
    app.emitValues({ ask: 3, needed: ['tier'] });
    await app.settle();
    expect(answers(app)).toEqual([[3, { tier: 'Gold' }]]);
  });

  it('a value that isn’t text doesn’t cross (its fallback shows), and one line says so without the value or its name', async () => {
    const app = await withValues(() => ({
      first_name: 'Ada',
      balance: 12400,
      tier: { name: 'Gold' },
    }));
    app.emitValues({ ask: 5, needed: ['first_name', 'balance', 'tier'] });
    await app.settle();
    expect(answers(app)).toEqual([[5, { first_name: 'Ada' }]]);
    const lines = app
      .lines()
      .filter((line) => line.includes('onMessageValues'));
    expect(lines).toHaveLength(1);
    expect(lines[0]).not.toMatch(/12400|Gold|balance|tier/);
  });

  it('null and undefined values are simply left out, with no line', async () => {
    const app = await withValues(() => ({
      first_name: null,
      balance: undefined,
      tier: 'Gold',
    }));
    app.emitValues({ ask: 6, needed: ['first_name', 'balance', 'tier'] });
    await app.settle();
    expect(answers(app)).toEqual([[6, { tier: 'Gold' }]]);
    expect(app.lines()).toEqual([]);
  });

  it.each([
    ['nothing', undefined],
    ['null', null],
    ['a text', 'Ada'],
    ['a number', 7],
    ['a list', ['Ada']],
    ['true', true],
  ])('an answer that is %s is no value at all', async (_name, given) => {
    const app = await withValues(() => given);
    app.emitValues({ ask: 7, needed: ['first_name'] });
    await app.settle();
    expect(answers(app)).toEqual([[7, {}]]);
    expect(app.guard.failureCount()).toBe(0);
  });

  it('a very long value is cut before it crosses (the add-on cuts it to what a message shows)', async () => {
    const app = await withValues(() => ({ first_name: 'A'.repeat(50000) }));
    app.emitValues({ ask: 8, needed: ['first_name'] });
    await app.settle();
    expect(answers(app)[0]![1].first_name).toHaveLength(1000);
  });

  it('values inherited from a prototype are not the app’s answer', async () => {
    const app = await withValues(() =>
      Object.create({ first_name: 'from the prototype' })
    );
    app.emitValues({ ask: 9, needed: ['first_name', 'toString'] });
    await app.settle();
    expect(answers(app)).toEqual([[9, {}]]);
  });

  it('the function gets a list of its own: changing it changes nothing', async () => {
    const app = await withValues((needed: string[]) => {
      needed.push('pin');
      needed[0] = 'pin';
      return { first_name: 'Ada', pin: '1234' };
    });
    app.emitValues({ ask: 10, needed: ['first_name'] });
    await app.settle();
    expect(answers(app)).toEqual([[10, { first_name: 'Ada' }]]);
  });

  it('names that aren’t names are not passed to the function; with none left it isn’t asked', async () => {
    const values = jest.fn((_needed: readonly string[]) => ({
      first_name: 'Ada',
    }));
    const app = await withValues(values);
    app.emitValues({
      ask: 11,
      needed: ['first_name', 'first_name', 7, 'has space', null, '__proto__'],
    });
    app.emitValues({ ask: 12, needed: [7, ''] });
    app.emitValues({ ask: 13, needed: 'first_name' });
    await app.settle();
    expect(values.mock.calls).toEqual([[['first_name']]]);
    expect(answers(app)).toEqual([
      [12, {}],
      [13, {}],
      [11, { first_name: 'Ada' }],
    ]);
  });
});

describe('a function that fails', () => {
  it('one that throws: the question is answered with nothing at once, nothing reaches the app, and the log has the error’s class only', async () => {
    const error = jest.spyOn(console, 'error').mockImplementation(() => {});
    const app = await withValues(() => {
      throw new RangeError('balance of Ada is ₦12,400');
    });
    expect(() =>
      app.emitValues({ ask: 1, needed: ['first_name'] })
    ).not.toThrow();
    // At once: the native add-on doesn't wait out its 300 ms for a function that already failed
    expect(answers(app)).toEqual([[1, {}]]);
    expect(app.lines()).toEqual([
      '[Clikgate Engage] in-app messages: step values.handler failed (RangeError).',
    ]);
    expect(error).not.toHaveBeenCalled();
  });

  it('one whose promise rejects: answered with nothing, and no rejection is left unhandled', async () => {
    const unhandled = jest.fn();
    process.on('unhandledRejection', unhandled);
    try {
      const app = await withValues(() =>
        Promise.reject(new Error('Ada, ₦12,400'))
      );
      app.emitValues({ ask: 2, needed: ['first_name'] });
      await app.settle();
      await new Promise((resolve) => setImmediate(resolve));
      expect(answers(app)).toEqual([[2, {}]]);
      expect(unhandled).not.toHaveBeenCalled();
      for (const line of app.lines()) expect(line).not.toMatch(/Ada|12,400/);
    } finally {
      process.off('unhandledRejection', unhandled);
    }
  });

  it('it is the app’s own code: however often it fails, in-app messages stay on', async () => {
    const app = await withValues(() => {
      throw new Error('again');
    });
    for (let ask = 1; ask <= 10; ask++) {
      app.emitValues({ ask, needed: ['first_name'] });
    }
    expect(app.guard.failureCount()).toBe(10);
    expect(app.guard.breakerOpen()).toBe(false);
    expect(app.api.ClikgateMessages.status()).toEqual({
      on: true,
      reason: null,
    });
    expect(answers(app)).toHaveLength(10);
  });

  it('an answer whose values throw when they are read is no value, and nothing reaches the app', async () => {
    const answer = {};
    Object.defineProperty(answer, 'first_name', {
      enumerable: true,
      get() {
        throw new Error('getter');
      },
    });
    const app = await withValues(() => answer);
    app.emitValues({ ask: 3, needed: ['first_name'] });
    await app.settle();
    expect(answers(app)).toEqual([[3, {}]]);
    expect(app.guard.breakerOpen()).toBe(false);
  });

  it('a thenable that throws from then, or answers twice, gives one answer', async () => {
    const twice = {
      then(resolve: (value: object) => void) {
        resolve({ first_name: 'Ada' });
        resolve({ first_name: 'Eve' });
      },
    };
    const throwing = {
      then() {
        throw new Error('then');
      },
    };
    const queue: unknown[] = [twice, throwing];
    const app = await withValues(() => queue.shift());
    app.emitValues({ ask: 4, needed: ['first_name'] });
    app.emitValues({ ask: 5, needed: ['first_name'] });
    await app.settle();
    expect(answers(app).sort((a, b) => a[0] - b[0])).toEqual([
      [4, { first_name: 'Ada' }],
      [5, {}],
    ]);
  });

  it('one that never answers: nothing is sent for that question, and after a few the function is left alone until one of them answers', async () => {
    const gives: Array<(answer: object) => void> = [];
    const values = jest.fn(
      () => new Promise<object>((resolve) => gives.push(resolve))
    );
    const app = await withValues(values);
    for (let ask = 1; ask <= MOST_WAITING; ask++) {
      app.emitValues({ ask, needed: ['first_name'] });
    }
    await app.settle();
    expect(values).toHaveBeenCalledTimes(MOST_WAITING);
    expect(app.native!.answerValues).not.toHaveBeenCalled();
    // The next questions are answered with nothing at once, without calling the function
    app.emitValues({ ask: 100, needed: ['first_name'] });
    app.emitValues({ ask: 101, needed: ['first_name'] });
    expect(values).toHaveBeenCalledTimes(MOST_WAITING);
    expect(answers(app)).toEqual([
      [100, {}],
      [101, {}],
    ]);
    // One of the early ones answers at last: it is passed on, and the function is asked again
    gives[0]!({ first_name: 'Ada' });
    await app.settle();
    expect(answers(app)[2]).toEqual([1, { first_name: 'Ada' }]);
    app.emitValues({ ask: 102, needed: ['first_name'] });
    expect(values).toHaveBeenCalledTimes(MOST_WAITING + 1);
  });

  it('a slow answer is still passed on once: whether it is in time is the native add-on’s to say', async () => {
    jest.useFakeTimers();
    const app = await withValues(
      () =>
        new Promise<object>((resolve) =>
          setTimeout(() => resolve({ first_name: 'Ada' }), 5000)
        )
    );
    app.emitValues({ ask: 6, needed: ['first_name'] });
    await app.settle();
    expect(app.native!.answerValues).not.toHaveBeenCalled();
    jest.advanceTimersByTime(5000);
    await app.settle();
    expect(answers(app)).toEqual([[6, { first_name: 'Ada' }]]);
    // This package starts no clock of its own for it
    expect(jest.getTimerCount()).toBe(0);
  });
});

describe('questions that overlap', () => {
  it('each gets its own answer, whatever order the answers come in', async () => {
    const gives = new Map<string, (answer: object) => void>();
    const app = await withValues(
      (needed: readonly string[]) =>
        new Promise<object>((resolve) => gives.set(needed[0]!, resolve))
    );
    app.emitValues({ ask: 1, needed: ['first_name'] });
    app.emitValues({ ask: 2, needed: ['balance'] });
    app.emitValues({ ask: 3, needed: ['tier'] });
    await app.settle();
    gives.get('tier')!({ tier: 'Gold', first_name: 'Ada' });
    gives.get('first_name')!({ first_name: 'Ada', balance: '₦1' });
    gives.get('balance')!({ balance: '₦1' });
    await app.settle();
    expect(answers(app)).toEqual([
      [3, { tier: 'Gold' }],
      [1, { first_name: 'Ada' }],
      [2, { balance: '₦1' }],
    ]);
  });

  it('a function that calls back into the package, or is asked again while it runs, breaks nothing', async () => {
    let depth = 0;
    let app!: App;
    const values = jest.fn((needed: readonly string[]) => {
      depth++;
      app.api.Engage.setLocalVariables(VARIABLES);
      app.api.Engage.onMessageValues(values);
      app.api.ClikgateMessages.setScreen('wallet');
      // The native add-on asks again before this call has returned
      if (depth === 1) app.emitValues({ ask: 2, needed: ['balance'] });
      return needed[0] === 'balance'
        ? { balance: '₦1' }
        : { first_name: 'Ada' };
    });
    app = await withValues(values);
    app.emitValues({ ask: 1, needed: ['first_name'] });
    await app.settle();
    expect(answers(app).sort((a, b) => a[0] - b[0])).toEqual([
      [1, { first_name: 'Ada' }],
      [2, { balance: '₦1' }],
    ]);
    expect(app.guard.failureCount()).toBe(0);
  });

  it('a function replaced while a question is open: the open one is answered by the old function, the next by the new', async () => {
    let give!: (answer: object) => void;
    const app = await withValues(
      () => new Promise<object>((resolve) => (give = resolve))
    );
    app.emitValues({ ask: 1, needed: ['first_name'] });
    app.api.Engage.onMessageValues(() => ({ first_name: 'new' }));
    app.emitValues({ ask: 2, needed: ['first_name'] });
    give({ first_name: 'old' });
    await app.settle();
    expect(answers(app).sort((a, b) => a[0] - b[0])).toEqual([
      [1, { first_name: 'old' }],
      [2, { first_name: 'new' }],
    ]);
  });
});

describe('an event that isn’t a question', () => {
  it.each([
    [undefined],
    [null],
    ['ask'],
    [{}],
    [{ needed: ['first_name'] }],
    [{ ask: '1', needed: ['first_name'] }],
    [{ ask: 0, needed: ['first_name'] }],
    [{ ask: 1.5, needed: ['first_name'] }],
    [{ ask: NaN, needed: ['first_name'] }],
    [{ ask: Infinity, needed: ['first_name'] }],
  ])(
    '%p: the function isn’t called, nothing is answered, nothing reaches the app',
    async (event) => {
      const values = jest.fn(() => ({ first_name: 'Ada' }));
      const app = await withValues(values);
      expect(() => app.emitValues(event)).not.toThrow();
      await app.settle();
      expect(values).not.toHaveBeenCalled();
      expect(app.native!.answerValues).not.toHaveBeenCalled();
      // The package's own step failed, by name
      expect(app.lines()).toEqual([
        '[Clikgate Engage] in-app messages: step values.ask failed (TypeError).',
      ]);
    }
  );
});

describe('a native module that fails to take the answer', () => {
  it.each([
    [
      'throws',
      () => {
        throw new Error('native');
      },
    ],
    ['rejects', () => Promise.reject(new Error('native'))],
    ['answers nonsense', () => ({ taken: 'maybe' })],
    ['is from before values existed', undefined],
  ])('answerValues %s: nothing reaches the app', async (_how, run) => {
    const unhandled = jest.fn();
    process.on('unhandledRejection', unhandled);
    try {
      const native = createNative() as Record<string, unknown>;
      if (run === undefined) {
        delete native.answerValues;
        delete native.setValuesSource;
        delete native.setLocalVariables;
      } else {
        native.answerValues = jest.fn(run as () => unknown);
      }
      const app = launch({ native: native as never });
      app.api.Engage.setLocalVariables(VARIABLES);
      app.api.Engage.onMessageValues(async () => ({ first_name: 'Ada' }));
      await app.api.ClikgateMessages.configure({ signingKeys: KEYS });
      app.api.Engage.setLocalVariables(VARIABLES);
      app.api.Engage.onMessageValues(null);
      app.api.Engage.onMessageValues(() => ({ first_name: 'Ada' }));
      expect(() =>
        app.emitValues({ ask: 1, needed: ['first_name'] })
      ).not.toThrow();
      await app.settle();
      await new Promise((resolve) => setImmediate(resolve));
      expect(unhandled).not.toHaveBeenCalled();
    } finally {
      process.off('unhandledRejection', unhandled);
    }
  });
});

describe('where in-app messages can’t run', () => {
  it.each([
    ['the old architecture', { newArchitecture: false }],
    ['no native code in the build', { native: null }],
    ['another platform', { platform: 'web' }],
    ['a Clikgate SDK that is too old', { sdk: '2.1.7' }],
  ])(
    '%s: both calls do nothing, and the function is never asked',
    async (_name, options) => {
      const values = jest.fn(() => ({ first_name: 'Ada' }));
      const app = launch(options);
      app.api.Engage.setLocalVariables(VARIABLES);
      app.api.Engage.onMessageValues(values);
      expect(
        await app.api.ClikgateMessages.configure({ signingKeys: KEYS })
      ).toBe(false);
      app.api.Engage.setLocalVariables(VARIABLES);
      app.api.Engage.onMessageValues(values);
      app.emitValues({ ask: 1, needed: ['first_name'] });
      await app.settle();
      expect(values).not.toHaveBeenCalled();
      expect(app.valuesListeners()).toBe(0);
      if (app.native !== null) {
        expect(app.native.configure).not.toHaveBeenCalled();
        expect(app.native.setLocalVariables).not.toHaveBeenCalled();
        expect(app.native.setValuesSource).not.toHaveBeenCalled();
        expect(app.native.answerValues).not.toHaveBeenCalled();
      }
    }
  );

  it('switched off by the app: the add-on is still told the names and whether there is a function, so switching on again needs nothing more', async () => {
    const app = await launchConfigured();
    app.api.ClikgateMessages.setEnabled(false);
    app.api.Engage.setLocalVariables(VARIABLES);
    app.api.Engage.onMessageValues(() => ({}));
    expect(app.native!.setLocalVariables).toHaveBeenCalledTimes(1);
    expect(app.native!.setValuesSource.mock.calls).toEqual([[true]]);
  });
});

describe('when the JavaScript is loaded again', () => {
  it('the new run has no function until the app gives one again, and listens to nothing until then', async () => {
    const first = await withValues(() => ({ first_name: 'Ada' }));
    expect(first.valuesListeners()).toBe(1);
    // A reload: new JavaScript, a new native module
    const second = launch();
    const RN = require('react-native');
    RN.DeviceEventEmitter.removeAllListeners('ClikgateMessagesValues');
    await second.api.ClikgateMessages.configure({ signingKeys: KEYS });
    expect(second.valuesListeners()).toBe(0);
    const sent = second.native!.configure.mock.calls[0]![0] as object;
    expect(Object.keys(sent)).not.toContain('values');
    // A question that still arrives (the native side asked the run that went) finds nobody
    expect(() =>
      second.emitValues({ ask: 9, needed: ['first_name'] })
    ).not.toThrow();
    expect(second.native!.answerValues).not.toHaveBeenCalled();
    // The app gives its function again, as it does at every start
    second.api.Engage.onMessageValues(() => ({ first_name: 'Eve' }));
    second.emitValues({ ask: 1, needed: ['first_name'] });
    await second.settle();
    expect(answers(second)).toEqual([[1, { first_name: 'Eve' }]]);
  });

  it('an answer of the run that went, arriving late, goes to its own module only', async () => {
    let give!: (answer: object) => void;
    const first = await withValues(
      () => new Promise<object>((resolve) => (give = resolve))
    );
    first.emitValues({ ask: 1, needed: ['first_name'] });
    await first.settle();
    const second = await launchConfigured();
    give({ first_name: 'Ada' });
    await first.settle();
    // The module of the run that went gets it (and drops it natively: that run's questions were
    // answered with nothing when it went); the new run's module hears nothing of it
    expect(answers(first)).toEqual([[1, { first_name: 'Ada' }]]);
    expect(second.native!.answerValues).not.toHaveBeenCalled();
  });
});

describe('a value goes to the native add-on on the phone, and nowhere else', () => {
  it('the only call that ever carries one is the answer; it is in no line, no other call and no console output', async () => {
    const SECRET = 'Zx9-secret-value';
    const outputs = ['log', 'info', 'warn', 'error', 'debug'].map((level) =>
      jest.spyOn(console, level as 'log').mockImplementation(() => {})
    );
    const native = createNative();
    const app = launch({ native });
    // (launch has its own spy on warn; this one replaces it for the whole test)
    app.api.Engage.setLocalVariables(VARIABLES);
    app.api.Engage.onMessageValues((async () => ({
      first_name: SECRET,
      balance: 7,
    })) as never);
    await app.api.ClikgateMessages.configure({ signingKeys: KEYS });
    app.emitValues({ ask: 1, needed: ['first_name', 'balance'] });
    await app.settle();
    await app.api.ClikgateMessages.checkSetup();
    app.api.ClikgateMessages.setScreen('wallet');
    for (const [name, fn] of Object.entries(native)) {
      const said = JSON.stringify((fn as jest.Mock).mock.calls);
      expect([name, said.includes(SECRET)]).toEqual([
        name,
        name === 'answerValues',
      ]);
    }
    for (const spy of outputs) {
      expect(JSON.stringify(spy.mock.calls)).not.toContain(SECRET);
    }
  });

  it('nothing of an answer is kept: the module that handles values holds the function, a count and a listener', () => {
    const { readFileSync } = require('fs');
    const { join } = require('path');
    const source: string = readFileSync(
      join(__dirname, '..', 'internal', 'values.ts'),
      'utf8'
    );
    // Its whole state, by name: no cache, no last answer
    expect(
      [...source.matchAll(/^(?:let|var) (\w+)/gm)].map((m) => m[1])
    ).toEqual(['source', 'stopListening', 'waiting']);
    // No module-level collection either: the constants are numbers, a pattern and a symbol
    expect(source).not.toMatch(
      /^(?:export )?const \w+[^=\n]*= (?:new |\[|\{)/m
    );
    // And it writes nothing but its fixed lines, which hold no ${…}
    expect(source).not.toMatch(/console\./);
    const said = [...source.matchAll(/say\(([\s\S]*?)\);/g)];
    expect(said).toHaveLength(2);
    for (const line of said) expect(line[1]).not.toMatch(/\$\{|`/);
  });
});

describe('many questions', () => {
  it('two thousand, answered plainly and by promise: one answer each, and nothing left waiting', async () => {
    let round = 0;
    const app = await withValues((needed: readonly string[]) => {
      round++;
      const answer = { [needed[0]!]: `v${round}` };
      return round % 2 === 0 ? answer : Promise.resolve(answer);
    });
    for (let ask = 1; ask <= 2000; ask++) {
      app.emitValues({ ask, needed: [ask % 3 === 0 ? 'balance' : 'tier'] });
      if (ask % 5 === 0) await app.settle();
    }
    await app.settle();
    const got = answers(app);
    expect(got).toHaveLength(2000);
    expect(new Set(got.map((answer) => answer[0])).size).toBe(2000);
    for (const [ask, values] of got) {
      expect(Object.keys(values)).toEqual([ask % 3 === 0 ? 'balance' : 'tier']);
    }
    expect(app.guard.failureCount()).toBe(0);
    // Nothing was left waiting: the function is still asked
    const before = round;
    app.emitValues({ ask: 5000, needed: ['tier'] });
    expect(round).toBe(before + 1);
  });
});
