/**
 * The React Native side's steps of "Check my setup", from the status alone: what the status
 * proves, in the order the package checks it, and nothing it doesn't prove.
 */
import { wrapperSteps } from '../features/setupSteps';
import { launch, launchConfigured } from './harness';

const ALL = [
  'react_native_platform',
  'new_architecture',
  'engage_native_code',
  'clikgate_sdk',
  'engage_bridge',
  'signing_keys',
  'engage_started',
  'enabled',
  'healthy',
];

const passed = (...names: string[]) =>
  names.map((name) => ({ name, passed: true }));
const failed = (name: string) => ({ name, passed: false });

afterEach(() => {
  jest.restoreAllMocks();
});

it('lists all nine steps as passed while in-app messages are on', () => {
  expect(wrapperSteps({ on: true, reason: null })).toEqual(passed(...ALL));
});

it.each([
  ['unsupported_platform', [], 'react_native_platform'],
  ['old_architecture', ALL.slice(0, 1), 'new_architecture'],
  ['not_linked', ALL.slice(0, 2), 'engage_native_code'],
  ['sdk_missing', ALL.slice(0, 3), 'clikgate_sdk'],
  ['sdk_too_old', ALL.slice(0, 3), 'clikgate_sdk'],
  ['sdk_too_new', ALL.slice(0, 3), 'clikgate_sdk'],
  ['native_mismatch', ALL.slice(0, 4), 'engage_bridge'],
  ['no_signing_keys', ALL.slice(0, 5), 'signing_keys'],
  ['native_refused', ALL.slice(0, 6), 'engage_started'],
  ['disabled', ALL.slice(0, 7), 'enabled'],
])(
  '%s: the steps checked before it passed, then it failed, and nothing after',
  (reason, before, failing) => {
    expect(wrapperSteps({ on: false, reason })).toEqual([
      ...passed(...before),
      failed(failing),
    ]);
  }
);

it('before configure nothing of the build is known: only the start is listed, as failed', () => {
  expect(wrapperSteps({ on: false, reason: 'not_configured' })).toEqual([
    failed('engage_started'),
  ]);
});

it('after repeated failures the build is known to be right, the start is not', () => {
  expect(wrapperSteps({ on: false, reason: 'circuit_open' })).toEqual([
    ...passed(...ALL.slice(0, 5)),
    failed('healthy'),
  ]);
});

it('every off reason the package has lists exactly one failed step, last', () => {
  const reasons = [
    'unsupported_platform',
    'old_architecture',
    'not_linked',
    'sdk_missing',
    'sdk_too_old',
    'sdk_too_new',
    'native_mismatch',
    'not_configured',
    'no_signing_keys',
    'native_refused',
    'disabled',
    'circuit_open',
  ];
  for (const reason of reasons) {
    const steps = wrapperSteps({ on: false, reason });
    expect(steps.filter((step) => !step.passed)).toHaveLength(1);
    expect(steps[steps.length - 1]!.passed).toBe(false);
    // In the package's order, each step once
    const order = steps.map((step) => ALL.indexOf(step.name));
    expect(order.every((at) => at >= 0)).toBe(true);
    expect([...order].sort((a, b) => a - b)).toEqual(order);
    expect(new Set(order).size).toBe(order.length);
  }
});

describe('a status it does not know lists nothing', () => {
  it.each([
    ['an unknown reason', { on: false, reason: 'something_new' }],
    ['no reason', { on: false, reason: null }],
    ['a reason in capitals', { on: false, reason: 'DISABLED' }],
    ['a reason that is a number', { on: false, reason: 3 }],
    ['on that is not true', { on: 'true', reason: null }],
    ['on that is 1', { on: 1, reason: null }],
    ['an empty object', {}],
    ['an array', ['disabled']],
  ])('%s', (_label, status) => {
    expect(wrapperSteps(status as never)).toEqual([]);
  });

  it.each([
    ['undefined', undefined],
    ['null', null],
    ['a number', 1],
    ['a string', 'disabled'],
    ['true', true],
  ])('%s', (_label, status) => {
    expect(wrapperSteps(status as never)).toEqual([]);
  });

  it('a status that throws when read', () => {
    const status = {
      get on(): never {
        throw new Error('read');
      },
      reason: null,
    };
    expect(() => wrapperSteps(status as never)).not.toThrow();
    expect(wrapperSteps(status as never)).toEqual([]);
  });

  it('a reason that is a property of every object', () => {
    expect(wrapperSteps({ on: false, reason: 'toString' })).toEqual([]);
    expect(wrapperSteps({ on: false, reason: '__proto__' })).toEqual([]);
  });
});

it('on wins over a reason left beside it', () => {
  expect(wrapperSteps({ on: true, reason: 'disabled' })).toEqual(
    passed(...ALL)
  );
});

it('gives new objects each time', () => {
  const first = wrapperSteps({ on: true, reason: null });
  first[0]!.passed = false;
  first.pop();
  expect(wrapperSteps({ on: true, reason: null })).toEqual(passed(...ALL));
});

describe('from the status of a real run', () => {
  it('a configured app: all nine passed', async () => {
    const app = await launchConfigured();
    expect(wrapperSteps(app.api.ClikgateMessages.status())).toEqual(
      passed(...ALL)
    );
  });

  it('switched off by the app: enabled failed', async () => {
    const app = await launchConfigured();
    app.api.ClikgateMessages.setEnabled(false);
    expect(wrapperSteps(app.api.ClikgateMessages.status())).toEqual([
      ...passed(...ALL.slice(0, 7)),
      failed('enabled'),
    ]);
  });

  it('a build without the native code: engage_native_code failed', async () => {
    const app = await launchConfigured({ native: null });
    expect(wrapperSteps(app.api.ClikgateMessages.status())).toEqual([
      ...passed(...ALL.slice(0, 2)),
      failed('engage_native_code'),
    ]);
  });

  it('the old architecture: new_architecture failed', async () => {
    const app = await launchConfigured({ newArchitecture: false });
    expect(wrapperSteps(app.api.ClikgateMessages.status())).toEqual([
      ...passed('react_native_platform'),
      failed('new_architecture'),
    ]);
  });

  it('an old Clikgate SDK: clikgate_sdk failed', async () => {
    const app = await launchConfigured({ sdk: '2.1.7' });
    expect(wrapperSteps(app.api.ClikgateMessages.status())).toEqual([
      ...passed(...ALL.slice(0, 3)),
      failed('clikgate_sdk'),
    ]);
  });

  it('no public key: signing_keys failed', async () => {
    const app = await launchConfigured({}, { signingKeys: [] });
    expect(wrapperSteps(app.api.ClikgateMessages.status())).toEqual([
      ...passed(...ALL.slice(0, 5)),
      failed('signing_keys'),
    ]);
  });

  it('before configure: engage_started failed', () => {
    const app = launch();
    expect(wrapperSteps(app.api.ClikgateMessages.status())).toEqual([
      failed('engage_started'),
    ]);
  });
});
