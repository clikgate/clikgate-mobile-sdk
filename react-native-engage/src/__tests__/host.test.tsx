/**
 * The overlay host: a native view without a size, in the app's window while in-app messages are
 * on. It has no children and changes nothing in the app's layout.
 */
import type { ReactTestRenderer } from 'react-test-renderer';

import { type App, HOST_VIEW, launch, launchConfigured } from './harness';

afterEach(() => {
  jest.restoreAllMocks();
});

function mount(app: App) {
  const { React, renderer } = app;
  const { Text } = require('react-native');
  let tree!: ReactTestRenderer;
  renderer.act(() => {
    tree = renderer.create(
      React.createElement(
        React.Fragment,
        null,
        React.createElement(Text, null, 'app'),
        React.createElement(app.api.ClikgateOverlayHost)
      )
    );
  });
  return tree;
}

const hosts = (tree: ReactTestRenderer) =>
  tree.root.findAll((node) => (node.type as unknown) === HOST_VIEW);

it('is one native view, out of the layout, without a size, that takes no touches', async () => {
  const app = await launchConfigured();
  const tree = mount(app);
  expect(hosts(tree)).toHaveLength(1);
  const { StyleSheet } = require('react-native');
  expect(StyleSheet.flatten(hosts(tree)[0]!.props.style)).toEqual({
    position: 'absolute',
    left: 0,
    top: 0,
    width: 0,
    height: 0,
  });
  expect(hosts(tree)[0]!.props.pointerEvents).toBe('none');
  expect(hosts(tree)[0]!.children).toEqual([]);
  expect(JSON.stringify(tree.toJSON())).toContain('app');
  app.renderer.act(() => tree.unmount());
});

it('is nothing before configure, appears when in-app messages start, and goes when they are switched off', async () => {
  const app = launch();
  const tree = mount(app);
  expect(hosts(tree)).toHaveLength(0);
  await app.renderer.act(async () => {
    await app.api.ClikgateMessages.configure({ signingKeys: ['cgpk_live_x'] });
  });
  expect(hosts(tree)).toHaveLength(1);
  app.renderer.act(() => app.api.ClikgateMessages.setEnabled(false));
  expect(hosts(tree)).toHaveLength(0);
  app.renderer.act(() => app.api.ClikgateMessages.setEnabled(true));
  expect(hosts(tree)).toHaveLength(1);
  app.renderer.act(() => tree.unmount());
});

it('mounted twice by mistake, it is simply there twice: nothing fails', async () => {
  const app = await launchConfigured();
  const first = mount(app);
  const second = mount(app);
  expect(hosts(first)).toHaveLength(1);
  expect(hosts(second)).toHaveLength(1);
  app.renderer.act(() => first.unmount());
  app.renderer.act(() => second.unmount());
  expect(app.guard.failureCount()).toBe(0);
});
