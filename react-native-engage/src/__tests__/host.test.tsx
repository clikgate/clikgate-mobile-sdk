/**
 * The overlay host: it draws nothing and has no view behind it. While at least one is in the
 * app's tree and in-app messages are on, the native add-on is told that messages may show over
 * the app; when the last one goes, or messages go off, it is told that they may not. It has no
 * children and changes nothing in the app's layout.
 */
import type { ReactTestRenderer } from 'react-test-renderer';

import { type App, PLACE_VIEW, launch, launchConfigured } from './harness';

afterEach(() => {
  jest.restoreAllMocks();
});

/** The app: its own text, and the host next to it. */
function screen(app: App) {
  const { React } = app;
  const { Text } = require('react-native');
  return React.createElement(
    React.Fragment,
    null,
    React.createElement(Text, null, 'app'),
    React.createElement(app.api.ClikgateOverlayHost)
  );
}

function mount(app: App) {
  let tree!: ReactTestRenderer;
  app.renderer.act(() => {
    tree = app.renderer.create(screen(app));
  });
  return tree;
}

/** What the app's own tree looks like without the host. */
function withoutHost(app: App) {
  const { React, renderer } = app;
  const { Text } = require('react-native');
  let tree!: ReactTestRenderer;
  renderer.act(() => {
    tree = renderer.create(React.createElement(Text, null, 'app'));
  });
  const shown = tree.toJSON();
  renderer.act(() => tree.unmount());
  return shown;
}

/** How often the native add-on was told "may show" and "may not". */
const told = (app: App) => [
  app.native!.attachOverlays.mock.calls.length,
  app.native!.detachOverlays.mock.calls.length,
];

it('draws nothing at all, in or out of the layout: the app’s tree is what it is without it', async () => {
  const app = await launchConfigured();
  const tree = mount(app);
  // Not one view of this package's, of any kind
  expect(tree.toJSON()).toEqual(withoutHost(app));
  expect(JSON.stringify(tree.toJSON())).toContain('app');
  expect(
    tree.root.findAll((node) => (node.type as unknown) === PLACE_VIEW)
  ).toHaveLength(0);
  app.renderer.act(() => tree.unmount());
  expect(app.guard.failureCount()).toBe(0);
});

it('tells the native add-on once, with nothing, that messages may show over the app; and once that they may not, when it goes', async () => {
  const app = await launchConfigured();
  expect(told(app)).toEqual([0, 0]);
  const tree = mount(app);
  expect(told(app)).toEqual([1, 0]);
  expect(app.native!.attachOverlays).toHaveBeenCalledWith();
  // Drawn again and again, it says nothing more
  for (let i = 0; i < 50; i++) {
    app.renderer.act(() => tree.update(screen(app)));
  }
  expect(told(app)).toEqual([1, 0]);
  app.renderer.act(() => tree.unmount());
  expect(told(app)).toEqual([1, 1]);
  expect(app.native!.detachOverlays).toHaveBeenCalledWith();
  expect(app.guard.failureCount()).toBe(0);
});

it('says nothing before configure; may show when in-app messages start, may not when they are switched off, may again when they are back', async () => {
  const app = launch();
  const tree = mount(app);
  expect(told(app)).toEqual([0, 0]);
  await app.renderer.act(async () => {
    await app.api.ClikgateMessages.configure({ signingKeys: ['cgpk_live_x'] });
  });
  expect(told(app)).toEqual([1, 0]);
  app.renderer.act(() => app.api.ClikgateMessages.setEnabled(false));
  expect(told(app)).toEqual([1, 1]);
  app.renderer.act(() => app.api.ClikgateMessages.setEnabled(true));
  expect(told(app)).toEqual([2, 1]);
  app.renderer.act(() => tree.unmount());
  expect(told(app)).toEqual([2, 2]);
});

it('taken out and put back, it tells again', async () => {
  const app = await launchConfigured();
  const first = mount(app);
  app.renderer.act(() => first.unmount());
  expect(told(app)).toEqual([1, 1]);
  const second = mount(app);
  expect(told(app)).toEqual([2, 1]);
  app.renderer.act(() => second.unmount());
  expect(told(app)).toEqual([2, 2]);
  expect(app.guard.failureCount()).toBe(0);
});

it('mounted twice by mistake: messages may show while either is there, and may not once both are gone', async () => {
  const app = await launchConfigured();
  const first = mount(app);
  const second = mount(app);
  expect(told(app)).toEqual([1, 0]);
  expect(first.toJSON()).toEqual(second.toJSON());
  app.renderer.act(() => first.unmount());
  expect(told(app)).toEqual([1, 0]);
  app.renderer.act(() => second.unmount());
  expect(told(app)).toEqual([1, 1]);
  expect(app.guard.failureCount()).toBe(0);
});

it('three failures switch in-app messages off: the host says "may not", once', async () => {
  const app = await launchConfigured();
  const tree = mount(app);
  expect(told(app)).toEqual([1, 0]);
  app.renderer.act(() => {
    for (let i = 0; i < 3; i++) app.emitAction(null);
  });
  expect(app.guard.breakerOpen()).toBe(true);
  expect(told(app)).toEqual([1, 1]);
  app.renderer.act(() => tree.unmount());
  expect(told(app)).toEqual([1, 1]);
});

it('while in-app messages are off it never tells: not linked, old architecture, no keys, switched off', async () => {
  for (const options of [
    { native: null },
    { newArchitecture: false },
    { sdk: '2.1.7' },
    { platform: 'web' },
  ]) {
    const app = launch(options);
    const tree = mount(app);
    await app.renderer.act(async () => {
      await app.api.ClikgateMessages.configure({
        signingKeys: ['cgpk_live_x'],
      });
    });
    expect(app.api.ClikgateMessages.status().on).toBe(false);
    if (app.native) expect(told(app)).toEqual([0, 0]);
    expect(tree.toJSON()).toEqual(withoutHost(app));
    app.renderer.act(() => tree.unmount());
    if (app.native) expect(told(app)).toEqual([0, 0]);
  }
  const none = launch();
  const tree = mount(none);
  await none.renderer.act(async () => {
    await none.api.ClikgateMessages.configure({ signingKeys: [] });
  });
  expect(none.api.ClikgateMessages.status()).toEqual({
    on: false,
    reason: 'no_signing_keys',
  });
  none.renderer.act(() => tree.unmount());
  expect(told(none)).toEqual([0, 0]);
  const off = launch();
  off.api.ClikgateMessages.setEnabled(false);
  const offTree = mount(off);
  await off.renderer.act(async () => {
    await off.api.ClikgateMessages.configure({ signingKeys: ['cgpk_live_x'] });
  });
  off.renderer.act(() => offTree.unmount());
  expect(told(off)).toEqual([0, 0]);
});
