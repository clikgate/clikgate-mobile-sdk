// The package is a bridge: it calls the native add-on and reports its answer, and never throws.
const native = {
  install: jest.fn<boolean, []>(),
  handle: jest.fn<boolean, [object]>(),
};

type Native = typeof native;

function load(module: Native | null | 'throws') {
  jest.resetModules();
  jest.doMock('../specs/NativeClikgateRichPush', () => {
    if (module === 'throws') throw new Error('not linked');
    return { __esModule: true, default: module };
  });
  return require('../index') as typeof import('../index');
}

beforeEach(() => {
  native.install.mockReset();
  native.handle.mockReset();
  jest.spyOn(console, 'warn').mockImplementation(() => {});
});

afterEach(() => jest.restoreAllMocks());

describe('installRichPush', () => {
  test('calls the native install once and answers true', () => {
    native.install.mockReturnValue(true);
    const { installRichPush } = load(native);
    expect(installRichPush()).toBe(true);
    expect(installRichPush()).toBe(true);
    expect(native.install).toHaveBeenCalledTimes(1);
    expect(console.warn).not.toHaveBeenCalled();
  });

  test('answers false when the native add-on refuses, warns in development, and asks again later', () => {
    native.install.mockReturnValue(false);
    const { installRichPush } = load(native);
    expect(installRichPush()).toBe(false);
    expect(installRichPush()).toBe(false);
    expect(native.install).toHaveBeenCalledTimes(2);
    expect(console.warn).toHaveBeenCalled();
  });

  test('answers false when the native module is not in the build', () => {
    expect(load(null).installRichPush()).toBe(false);
  });

  test('answers false, never throws, when loading or calling the native module fails', () => {
    expect(load('throws').installRichPush()).toBe(false);
    native.install.mockImplementation(() => {
      throw new Error('native failure');
    });
    expect(load(native).installRichPush()).toBe(false);
  });

  test('a native answer that is not true counts as not installed', () => {
    native.install.mockReturnValue(undefined as unknown as boolean);
    expect(load(native).installRichPush()).toBe(false);
  });
});

describe('handleRichPush', () => {
  test('hands the data to the native add-on unchanged and reports its answer', () => {
    const data = { cg_t: 'rp', nested: { a: 1 } };
    native.handle.mockReturnValue(true);
    const { handleRichPush } = load(native);
    expect(handleRichPush(data)).toBe(true);
    expect(native.handle).toHaveBeenCalledWith(data);
    native.handle.mockReturnValue(false);
    expect(handleRichPush({ other: 'push' })).toBe(false);
  });

  test('needs no install first (a background handler runs before the app starts)', () => {
    native.handle.mockReturnValue(true);
    const { handleRichPush } = load(native);
    expect(handleRichPush({ cg_t: 'rp' })).toBe(true);
    expect(native.install).not.toHaveBeenCalled();
  });

  test('answers false for no data, without calling native', () => {
    const { handleRichPush } = load(native);
    expect(handleRichPush(null)).toBe(false);
    expect(handleRichPush(undefined)).toBe(false);
    expect(native.handle).not.toHaveBeenCalled();
  });

  test('answers false, never throws, when the module is missing or fails', () => {
    expect(load(null).handleRichPush({ cg_t: 'rp' })).toBe(false);
    expect(load('throws').handleRichPush({ cg_t: 'rp' })).toBe(false);
    native.handle.mockImplementation(() => {
      throw new Error('native failure');
    });
    expect(load(native).handleRichPush({ cg_t: 'rp' })).toBe(false);
  });

  test('a native answer that is not true counts as not handled', () => {
    native.handle.mockReturnValue(undefined as unknown as boolean);
    expect(load(native).handleRichPush({ cg_t: 'rp' })).toBe(false);
  });
});

test('importing the package calls nothing native', () => {
  load(native);
  expect(native.install).not.toHaveBeenCalled();
  expect(native.handle).not.toHaveBeenCalled();
});
