/**
 * `<ClikgateScreen name />`: reports the screen when it mounts and when its name changes, renders
 * nothing, and leaves the app's tree as it was.
 */
import type { ReactTestRenderer } from 'react-test-renderer';

import type * as ScreenModule from '../features/ClikgateScreen';
import { type App, launch, launchConfigured } from './harness';

afterEach(() => {
  jest.restoreAllMocks();
});

/** The component, from the same run of the app as `app`. */
function screenOf(): typeof ScreenModule.ClikgateScreen {
  return (require('../features/ClikgateScreen') as typeof ScreenModule)
    .ClikgateScreen;
}

/** The app's own screen: two texts, with a ClikgateScreen between them when `name` is given. */
function appTree(app: App, name: unknown, withScreen = true) {
  const { React } = app;
  const { Text, View } = require('react-native');
  const ClikgateScreen = screenOf();
  return React.createElement(
    View,
    { testID: 'root' },
    React.createElement(Text, null, 'above'),
    withScreen
      ? React.createElement(ClikgateScreen as never, { name } as never)
      : null,
    React.createElement(Text, null, 'below')
  );
}

function mount(app: App, name: unknown): ReactTestRenderer {
  let tree!: ReactTestRenderer;
  app.renderer.act(() => {
    tree = app.renderer.create(appTree(app, name));
  });
  return tree;
}

function rename(app: App, tree: ReactTestRenderer, name: unknown): void {
  app.renderer.act(() => tree.update(appTree(app, name)));
}

it('reports the screen to the native add-on when it mounts', async () => {
  const app = await launchConfigured();
  const tree = mount(app, 'wallet');
  expect(app.native!.setScreen).toHaveBeenCalledTimes(1);
  expect(app.native!.setScreen).toHaveBeenLastCalledWith('wallet');
  app.renderer.act(() => tree.unmount());
});

it('reports it again when the name changes, and not when it stays', async () => {
  const app = await launchConfigured();
  const tree = mount(app, 'wallet');
  rename(app, tree, 'wallet');
  expect(app.native!.setScreen).toHaveBeenCalledTimes(1);
  rename(app, tree, 'cards');
  expect(app.native!.setScreen).toHaveBeenCalledTimes(2);
  expect(app.native!.setScreen).toHaveBeenLastCalledWith('cards');
  rename(app, tree, 'wallet');
  expect(app.native!.setScreen).toHaveBeenLastCalledWith('wallet');
  expect(app.native!.setScreen).toHaveBeenCalledTimes(3);
  app.renderer.act(() => tree.unmount());
});

it('says nothing when it unmounts: the next screen reports itself', async () => {
  const app = await launchConfigured();
  const tree = mount(app, 'wallet');
  app.renderer.act(() => tree.unmount());
  expect(app.native!.setScreen).toHaveBeenCalledTimes(1);
  const next = mount(app, 'home');
  expect(app.native!.setScreen).toHaveBeenLastCalledWith('home');
  app.renderer.act(() => next.unmount());
  expect(app.guard.failureCount()).toBe(0);
});

it('mounted before configure, the screen reaches the native add-on when it starts', async () => {
  const app = launch();
  const tree = mount(app, 'home');
  expect(app.native!.setScreen).not.toHaveBeenCalled();
  expect(app.native!.configure).not.toHaveBeenCalled();
  await app.renderer.act(async () => {
    await app.api.ClikgateMessages.configure({ signingKeys: ['cgpk_live_x'] });
  });
  expect(app.native!.configure).toHaveBeenCalledWith(
    expect.objectContaining({ screen: 'home' })
  );
  app.renderer.act(() => tree.unmount());
});

it('the latest of two mounted at once is the screen', async () => {
  const app = await launchConfigured();
  const first = mount(app, 'home');
  const second = mount(app, 'wallet');
  expect(app.native!.setScreen).toHaveBeenLastCalledWith('wallet');
  app.renderer.act(() => first.unmount());
  app.renderer.act(() => second.unmount());
});

it('renders nothing and leaves the app around it as it was', async () => {
  const app = await launchConfigured();
  let without!: ReactTestRenderer;
  app.renderer.act(() => {
    without = app.renderer.create(appTree(app, 'wallet', false));
  });
  const tree = mount(app, 'wallet');
  expect(tree.toJSON()).toEqual(without.toJSON());
  const root = tree.root.findByProps({ testID: 'root' });
  const texts = root.findAll((node) => (node.type as unknown) === 'Text');
  expect(texts.map((node) => node.props.children)).toEqual(['above', 'below']);
  // Nothing native and nothing of the package's own is drawn for it
  expect(JSON.stringify(tree.toJSON())).not.toMatch(/Clikgate/);
  rename(app, tree, 'cards');
  expect(tree.toJSON()).toEqual(without.toJSON());
  app.renderer.act(() => tree.unmount());
  app.renderer.act(() => without.unmount());
});

it('ignores children', async () => {
  const app = await launchConfigured();
  const { Text } = require('react-native');
  const ClikgateScreen = screenOf();
  let tree!: ReactTestRenderer;
  app.renderer.act(() => {
    tree = app.renderer.create(
      app.React.createElement(
        ClikgateScreen as never,
        { name: 'wallet' } as never,
        app.React.createElement(Text, null, 'child')
      )
    );
  });
  expect(tree.toJSON()).toBeNull();
  expect(app.native!.setScreen).toHaveBeenLastCalledWith('wallet');
  app.renderer.act(() => tree.unmount());
});

describe('a name that is not one', () => {
  it.each([
    ['the empty string', ''],
    ['only spaces', '   '],
    ['101 characters', 'a'.repeat(101)],
    ['a number', 7],
    ['null', null],
    ['undefined', undefined],
    ['an object', { name: 'wallet' }],
  ])('%s reports nothing and breaks nothing', async (_label, name) => {
    const app = await launchConfigured();
    const error = jest.spyOn(console, 'error');
    const tree = mount(app, name);
    expect(app.native!.setScreen).not.toHaveBeenCalled();
    expect(tree.toJSON()).not.toBeNull();
    rename(app, tree, 'wallet');
    expect(app.native!.setScreen).toHaveBeenLastCalledWith('wallet');
    app.renderer.act(() => tree.unmount());
    expect(error).not.toHaveBeenCalled();
    expect(app.guard.failureCount()).toBe(0);
  });
});

describe('React asks the component where it is in the code', () => {
  it('called without props, outside a render, it returns null and does nothing', () => {
    const app = launch();
    const error = jest.spyOn(console, 'error');
    const ClikgateScreen = screenOf() as (props?: unknown) => unknown;
    expect(ClikgateScreen()).toBeNull();
    expect(ClikgateScreen(undefined)).toBeNull();
    expect(ClikgateScreen(null)).toBeNull();
    expect(app.native!.setScreen).not.toHaveBeenCalled();
    expect(error).not.toHaveBeenCalled();
    expect(app.guard.failureCount()).toBe(0);
  });
});

describe('where in-app messages can not run', () => {
  it.each([
    ['without the native code', { native: null }],
    ['on the old architecture', { newArchitecture: false }],
    ['on the web', { platform: 'web' }],
    ['without the Clikgate SDK', { sdkInstalled: false }],
  ])('%s it renders nothing and breaks nothing', async (_label, options) => {
    const app = await launchConfigured(options);
    const tree = mount(app, 'wallet');
    rename(app, tree, 'cards');
    expect(JSON.stringify(tree.toJSON())).toContain('above');
    app.renderer.act(() => tree.unmount());
    expect(app.guard.failureCount()).toBe(0);
  });

  it('switched off by the app, the screen is still told (it holds for when messages come back)', async () => {
    const app = await launchConfigured();
    app.api.ClikgateMessages.setEnabled(false);
    const tree = mount(app, 'wallet');
    expect(app.native!.setScreen).toHaveBeenLastCalledWith('wallet');
    app.renderer.act(() => tree.unmount());
  });
});

it('a failure inside setScreen stays inside the package', async () => {
  const app = await launchConfigured();
  app.guard.setHarnessForTests({
    enter(site) {
      if (site === 'api.setScreen') throw new Error('broken');
    },
    settle: (_site, value) => value,
  });
  const tree = mount(app, 'wallet');
  expect(JSON.stringify(tree.toJSON())).toContain('below');
  expect(app.native!.setScreen).not.toHaveBeenCalled();
  expect(app.guard.failureCount()).toBe(1);
  app.guard.setHarnessForTests(null);
  rename(app, tree, 'cards');
  expect(app.native!.setScreen).toHaveBeenLastCalledWith('cards');
  app.renderer.act(() => tree.unmount());
});
