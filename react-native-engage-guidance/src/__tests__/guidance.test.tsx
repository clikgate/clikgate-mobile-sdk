// installGuidance() is a bridge: it calls the native add-on's install() and reports its answer, and never throws.
// <ClikgateAnchor> is a plain View the native add-ons find by its nativeID.
import { View } from 'react-native';
import { create, act } from 'react-test-renderer';

const native = { install: jest.fn<boolean, []>() };

function load(module: { install: jest.Mock } | null | 'throws') {
  jest.resetModules();
  jest.doMock('../specs/NativeClikgateEngageGuidance', () => {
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

describe('installGuidance', () => {
  test('calls the native install once and answers true', () => {
    native.install.mockReturnValue(true);
    const { installGuidance } = load(native);
    expect(installGuidance()).toBe(true);
    expect(installGuidance()).toBe(true);
    expect(native.install).toHaveBeenCalledTimes(1);
    expect(console.warn).not.toHaveBeenCalled();
  });

  test('answers false when the native add-on and Clikgate Engage are not the same version, and asks again later', () => {
    native.install.mockReturnValue(false);
    const { installGuidance } = load(native);
    expect(installGuidance()).toBe(false);
    expect(installGuidance()).toBe(false);
    expect(native.install).toHaveBeenCalledTimes(2);
    expect(console.warn).toHaveBeenCalled();
  });

  test('answers false when the native module is not in the build', () => {
    expect(load(null).installGuidance()).toBe(false);
  });

  test('answers false, never throws, when loading or calling the native module fails', () => {
    expect(load('throws').installGuidance()).toBe(false);
    native.install.mockImplementation(() => {
      throw new Error('native failure');
    });
    expect(load(native).installGuidance()).toBe(false);
  });

  test('a native answer that is not true counts as not installed', () => {
    native.install.mockReturnValue(undefined as unknown as boolean);
    expect(load(native).installGuidance()).toBe(false);
  });
});

describe('ClikgateAnchor', () => {
  test('is a View that keeps its props and children, marked with its name and never flattened away', () => {
    const { ClikgateAnchor } = load(null);
    let tree!: ReturnType<typeof create>;
    act(() => {
      tree = create(
        <ClikgateAnchor name="deposit_button" style={{ margin: 4 }} testID="t">
          <View testID="child" />
        </ClikgateAnchor>
      );
    });
    const view = tree.root.findByType(View);
    expect(view.props.nativeID).toBe('clikgate-anchor:deposit_button');
    expect(view.props.collapsable).toBe(false);
    expect(view.props.style).toEqual({ margin: 4 });
    expect(view.props.testID).toBe('t');
    expect(view.props.name).toBeUndefined();
    expect(tree.root.findByProps({ testID: 'child' })).toBeTruthy();
  });

  test('works without the native add-ons and without installGuidance()', () => {
    const { ClikgateAnchor } = load('throws');
    let tree!: ReturnType<typeof create>;
    act(() => {
      tree = create(<ClikgateAnchor name="x" />);
    });
    expect(tree.root.findByType(View).props.nativeID).toBe('clikgate-anchor:x');
  });
});

test('importing the package calls nothing native', () => {
  load(native);
  expect(native.install).not.toHaveBeenCalled();
});
