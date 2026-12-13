/**
 * Stories, tappable blocks and wide windows are the native add-ons': the row of story circles is
 * drawn by the native place view, a story plays in the add-on's own host over the app, a tap on
 * any block is checked and performed natively. What this package owes them: a place gives a row
 * of circles its room and leaves no gap when the row goes, the place takes whatever width the app
 * gives it (the add-on centres a message that may not grow that wide), and nothing in JavaScript
 * or the glue can name, open or change a story.
 */
import { readFileSync, readdirSync } from 'fs';
import { join } from 'path';
import type { ReactTestInstance, ReactTestRenderer } from 'react-test-renderer';

import { type App, PLACE_VIEW, heightEvent, launchConfigured } from './harness';

afterEach(() => {
  jest.useRealTimers();
  jest.restoreAllMocks();
});

const ROOT = join(__dirname, '..', '..');
const read = (...parts: string[]) => readFileSync(join(ROOT, ...parts), 'utf8');
const KOTLIN_DIR = join(
  'android',
  'src',
  'main',
  'java',
  'com',
  'clikgate',
  'reactnative',
  'messages'
);

function mount(app: App, props: Record<string, unknown>) {
  const { React, renderer } = app;
  const { Text, View } = require('react-native');
  let tree!: ReactTestRenderer;
  renderer.act(() => {
    tree = renderer.create(
      React.createElement(
        View,
        null,
        React.createElement(Text, null, 'above'),
        React.createElement(app.api.ClikgatePlace, props as never),
        React.createElement(Text, null, 'below')
      )
    );
  });
  return tree;
}

function nativeView(tree: ReactTestRenderer): ReactTestInstance {
  return tree.root.findAll((node) => (node.type as unknown) === PLACE_VIEW)[0]!;
}

function container(tree: ReactTestRenderer): ReactTestInstance {
  let node = nativeView(tree).parent!;
  while (typeof node.type !== 'string') node = node.parent!;
  return node;
}

function flat(style: unknown): Record<string, unknown> {
  const { StyleSheet } = require('react-native');
  return (StyleSheet.flatten(style) ?? {}) as Record<string, unknown>;
}

function send(app: App, tree: ReactTestRenderer, event: unknown): void {
  app.renderer.act(() => {
    (nativeView(tree).props.onPlaceHeight as (e: unknown) => void)(event);
  });
}

describe('a place that holds a row of story circles', () => {
  it('gives the row the room the native place asks for, with the app’s margins, like any message', async () => {
    jest.useFakeTimers();
    const app = await launchConfigured();
    const tree = mount(app, {
      name: 'home_stories',
      style: { marginVertical: 12, marginHorizontal: 16 },
    });
    // Nothing yet: no circle is offered before every part of its story is stored
    expect(flat(container(tree).props.style)).toMatchObject({
      height: 0,
      marginTop: 0,
      marginBottom: 0,
    });
    // The row comes in, in the native place's short move
    send(app, tree, heightEvent(104, true));
    expect(flat(nativeView(tree).props.style).height).toBe(104);
    app.renderer.act(() => {
      jest.advanceTimersByTime(400);
    });
    const style = flat(container(tree).props.style);
    // The app's own margins are back with the row (while empty they were zero)
    expect(style).toMatchObject({ marginVertical: 12, marginHorizontal: 16 });
    expect(style.marginTop).toBeUndefined();
    expect(style.marginBottom).toBeUndefined();
    // At rest the row isn't cut by the place (a ring's shadow, a label that grew with the text size)
    expect(style.overflow).toBe('visible');
  });

  it('a row that changes its height (a larger text size, a label on two lines) is followed at once', async () => {
    jest.useFakeTimers();
    const app = await launchConfigured();
    const tree = mount(app, { name: 'home_stories' });
    send(app, tree, heightEvent(104, false));
    send(app, tree, heightEvent(131.5, false));
    expect(flat(nativeView(tree).props.style).height).toBe(131.5);
  });

  it('collapses with no gap when the last circle goes: no height, no margin, nothing left behind', async () => {
    jest.useFakeTimers();
    const app = await launchConfigured();
    const tree = mount(app, {
      name: 'home_stories',
      style: { marginVertical: 12, padding: 8, borderWidth: 1 },
    });
    send(app, tree, heightEvent(104, false));
    send(app, tree, heightEvent(0, true));
    app.renderer.act(() => {
      jest.advanceTimersByTime(400);
    });
    expect(flat(nativeView(tree).props.style).height).toBe(0);
    expect(flat(container(tree).props.style)).toMatchObject({
      height: 0,
      marginTop: 0,
      marginBottom: 0,
      paddingTop: 0,
      paddingBottom: 0,
      borderTopWidth: 0,
      borderBottomWidth: 0,
      minHeight: 0,
      overflow: 'hidden',
    });
    const shown = JSON.stringify(tree.toJSON());
    expect(shown).toContain('above');
    expect(shown).toContain('below');
  });

  it('the place is told nothing about what it holds: a height and whether it moves, nothing else', () => {
    const spec = read('src', 'specs', 'ClikgatePlaceViewNativeComponent.ts');
    const event = spec.slice(
      spec.indexOf('type PlaceHeightEvent'),
      spec.indexOf('}>;')
    );
    expect([...event.matchAll(/^\s{2}(\w+): /gm)].map((m) => m[1])).toEqual([
      'height',
      'animated',
    ]);
    const props = spec.slice(
      spec.indexOf('export interface NativeProps'),
      spec.indexOf('\n}\n', spec.indexOf('export interface NativeProps'))
    );
    expect([...props.matchAll(/^\s{2}(\w+)\??: /gm)].map((m) => m[1])).toEqual([
      'placeKey',
      'screenName',
      'onPlaceHeight',
    ]);
  });
});

describe('wide windows', () => {
  it('the place takes the width the app gives it and sets none of its own: the native add-on centres a message that may not grow that wide', async () => {
    const app = await launchConfigured();
    const tree = mount(app, { name: 'home_top' });
    send(app, tree, heightEvent(120, false));
    const outer = flat(container(tree).props.style);
    const inner = flat(nativeView(tree).props.style);
    for (const style of [outer, inner]) {
      expect(style.width).toBeUndefined();
      expect(style.maxWidth).toBeUndefined();
      expect(
        style.alignSelf === undefined || style.alignSelf === 'stretch'
      ).toBe(true);
    }
    expect(inner.alignSelf).toBe('stretch');
    expect(outer.alignItems).toBe('stretch');
  });

  it('the glue measures the native place for the whole width it has, whatever the window', () => {
    const place = read(KOTLIN_DIR, 'RNClikgatePlaceView.kt');
    expect(place).toMatch(
      /native\.measure\(MeasureSpec\.makeMeasureSpec\(width, MeasureSpec\.EXACTLY\), MeasureSpec\.makeMeasureSpec\(0, MeasureSpec\.UNSPECIFIED\)\)\s+native\.layout\(0, 0, width, native\.measuredHeight\)/
    );
    expect(place).toContain(
      'addView(native, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))'
    );
    const swift = read('ios', 'ClikgateMessagesRN.swift');
    expect(swift).toMatch(
      /place\.frame = CGRect\(x: 0, y: 0, width: bounds\.width, height: EngageHooks\.height\(of: place\)\)/
    );
    // No width limit, window size or screen size is read or set by the glue: those rules are the add-on's
    for (const text of [place, swift, read('ios', 'RNClikgatePlaceView.mm')]) {
      expect(text).not.toMatch(
        /600|640|480|UIScreen|widthPixels|displayMetrics|smallestScreenWidthDp|isTablet|userInterfaceIdiom/
      );
    }
  });
});

describe('a story is the native add-on’s, from its signature to its last part', () => {
  const sources: Array<[string, string]> = [
    ['module spec', read('src', 'specs', 'NativeClikgateMessages.ts')],
    ['place spec', read('src', 'specs', 'ClikgatePlaceViewNativeComponent.ts')],
    ...readdirSync(join(ROOT, KOTLIN_DIR))
      .filter((f) => f.endsWith('.kt'))
      .map((f): [string, string] => [f, read(KOTLIN_DIR, f)]),
    ...readdirSync(join(ROOT, 'ios'))
      .filter((f) => /\.(mm|swift|h)$/.test(f))
      .map((f): [string, string] => [f, read('ios', f)]),
  ];

  it('no method, argument, prop or event of the bridge names a story, a circle, a part or a tap', () => {
    const code = (text: string) =>
      text
        .split('\n')
        .filter((line) => !/^\s*(\/\/|\/\*|\*|#)/.test(line))
        .join('\n');
    expect(sources.length).toBeGreaterThanOrEqual(17);
    for (const [name, text] of sources) {
      const hits = code(text)
        .split('\n')
        .filter((line) =>
          /stor(y|ies)|circle|tappable|\bseen\b(?!\.)/i.test(line)
        )
        // (the Android glue's own arithmetic of what can be seen of a place is named `seen`)
        .filter(
          (line) => !/\bseen\b/.test(line) || /stor(y|ies)|circle/i.test(line)
        );
      expect([name, hits]).toEqual([name, []]);
    }
  });

  it('the public API has no call that opens, closes or lists stories, and no event a listener could take them from', () => {
    const listing = read('api', 'public-api.txt').toLowerCase();
    expect(listing).not.toMatch(/stor(y|ies)|circle|part|tap|event|listener/);
  });

  it('a story shows over the app only while the overlay host is mounted, as every pop-up: the one switch for both is the add-on’s', async () => {
    const app = await launchConfigured();
    const { React, renderer } = app;
    expect(app.native!.attachOverlays).not.toHaveBeenCalled();
    let tree!: ReactTestRenderer;
    renderer.act(() => {
      tree = renderer.create(React.createElement(app.api.ClikgateOverlayHost));
    });
    expect(app.native!.attachOverlays).toHaveBeenCalledTimes(1);
    renderer.act(() => tree.unmount());
    expect(app.native!.detachOverlays).toHaveBeenCalledTimes(1);
    // One call each way, with nothing in it: no kind of message is named
    expect(app.native!.attachOverlays.mock.calls[0]).toEqual([]);
    expect(app.native!.detachOverlays.mock.calls[0]).toEqual([]);
  });
});
