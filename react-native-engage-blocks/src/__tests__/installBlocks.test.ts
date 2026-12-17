// installBlocks() is a bridge: it calls the native add-on's install() and reports its answer, and never throws.
const native = { install: jest.fn<boolean, []>() };

function load(module: { install: jest.Mock } | null | 'throws') {
  jest.resetModules();
  jest.doMock('../specs/NativeClikgateEngageBlocks', () => {
    if (module === 'throws') throw new Error('not linked');
    return { __esModule: true, default: module };
  });
  return require('../index') as typeof import('../index');
}

beforeEach(() => {
  native.install.mockReset();
  jest.spyOn(console, 'warn').mockImplementation(() => {});
});

afterEach(() => jest.restoreAllMocks());

test('calls the native install once and answers true', () => {
  native.install.mockReturnValue(true);
  const { installBlocks } = load(native);
  expect(installBlocks()).toBe(true);
  expect(installBlocks()).toBe(true);
  expect(native.install).toHaveBeenCalledTimes(1);
  expect(console.warn).not.toHaveBeenCalled();
});

test('answers false when the native add-on and Clikgate Engage are not the same version, and asks again later', () => {
  native.install.mockReturnValue(false);
  const { installBlocks } = load(native);
  expect(installBlocks()).toBe(false);
  expect(installBlocks()).toBe(false);
  expect(native.install).toHaveBeenCalledTimes(2);
  expect(console.warn).toHaveBeenCalled();
});

test('answers false when the native module is not in the build', () => {
  const { installBlocks } = load(null);
  expect(installBlocks()).toBe(false);
});

test('answers false, never throws, when loading or calling the native module fails', () => {
  expect(load('throws').installBlocks()).toBe(false);
  native.install.mockImplementation(() => {
    throw new Error('native failure');
  });
  expect(load(native).installBlocks()).toBe(false);
});

test('a native answer that is not true counts as not installed', () => {
  native.install.mockReturnValue(undefined as unknown as boolean);
  expect(load(native).installBlocks()).toBe(false);
});

test('importing the package calls nothing native', () => {
  load(native);
  expect(native.install).not.toHaveBeenCalled();
});
