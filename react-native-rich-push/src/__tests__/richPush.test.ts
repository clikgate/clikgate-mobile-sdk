// The package is a bridge: it calls the native add-on and reports its answer, and never throws.
const native = {
  install: jest.fn<boolean, [string[], string | null]>(),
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
  test('calls the native install once, with the keys and the App Group, and answers true', () => {
    native.install.mockReturnValue(true);
    const { installRichPush } = load(native);
    const keys = ['cgpk_live_a', 'cgpk_test_b'];
    expect(installRichPush(keys, 'group.example.app')).toBe(true);
    expect(installRichPush(keys)).toBe(true);
    expect(native.install).toHaveBeenCalledTimes(1);
    expect(native.install).toHaveBeenCalledWith(keys, 'group.example.app');
    expect(native.install.mock.calls[0]![0]).not.toBe(keys);
    expect(console.warn).not.toHaveBeenCalled();
  });

  test('without an App Group it passes null (the Info.plist entry is used)', () => {
    native.install.mockReturnValue(true);
    load(native).installRichPush(['cgpk_live_a']);
    expect(native.install).toHaveBeenCalledWith(['cgpk_live_a'], null);
  });

  test('answers false when the native add-on refuses, warns in development, and asks again later', () => {
    native.install.mockReturnValue(false);
    const { installRichPush } = load(native);
    expect(installRichPush(['cgpk_live_a'])).toBe(false);
    expect(installRichPush(['cgpk_live_a'])).toBe(false);
    expect(native.install).toHaveBeenCalledTimes(2);
    expect(console.warn).toHaveBeenCalled();
  });

  test('answers false when the native module is not in the build', () => {
    expect(load(null).installRichPush(['cgpk_live_a'])).toBe(false);
  });

  test('answers false, never throws, when loading or calling the native module fails', () => {
    expect(load('throws').installRichPush(['cgpk_live_a'])).toBe(false);
    native.install.mockImplementation(() => {
      throw new Error('native failure');
    });
    expect(load(native).installRichPush(['cgpk_live_a'])).toBe(false);
    expect(
      load(native).installRichPush(null as unknown as readonly string[])
    ).toBe(false);
  });

  test('a native answer that is not true counts as not installed', () => {
    native.install.mockReturnValue(undefined as unknown as boolean);
    expect(load(native).installRichPush(['cgpk_live_a'])).toBe(false);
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
