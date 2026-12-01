/**
 * The theme's native side, checked as text: the Kotlin and the Swift bridge read the keys the
 * JavaScript sends and the same seven colour tokens, use only what the rest of the glue may use,
 * and call the add-on's theme with the initialiser labels it declares (as the stand-in module for
 * the iOS type-check has them).
 */
import { readFileSync } from 'fs';
import { join } from 'path';

import { themeArgs } from '../features/theme';

const ROOT = join(__dirname, '..', '..');
const read = (...parts: string[]) => readFileSync(join(ROOT, ...parts), 'utf8');

const kotlin = read(
  'android',
  'src',
  'main',
  'java',
  'com',
  'clikgate',
  'reactnative',
  'messages',
  'ThemeBridge.kt'
);
const swift = read('ios', 'ClikgateThemeRN.swift');
const standIn = read(
  'scripts',
  'ios-addon-standin',
  'ClikgateMessagesStandIn.swift'
);

const TOKENS = [
  'primary',
  'secondary',
  'surface',
  'text',
  'accent',
  'onPrimary',
  'muted',
];

/** The text between the bracket that opens at `start` and the one that closes it. */
function inside(text: string, start: number): string {
  let depth = 0;
  for (let at = start; at < text.length; at++) {
    const ch = text[at]!;
    if ('([{'.includes(ch)) depth++;
    if (')]}'.includes(ch)) {
      depth--;
      if (depth === 0) return text.slice(start + 1, at);
    }
  }
  return '';
}

/** The labels of a Swift parameter or argument list, in order. */
function labels(list: string): string[] {
  const out: string[] = [];
  let depth = 0;
  let part = '';
  for (const ch of `${list},`) {
    if ('([{'.includes(ch)) depth++;
    if (')]}'.includes(ch)) depth--;
    if (ch === ',' && depth === 0) {
      const label = /^\s*(\w+)\s*:/.exec(part);
      if (label) out.push(label[1]!);
      part = '';
    } else {
      part += ch;
    }
  }
  return out;
}

const swiftKeys = [...swift.matchAll(/args\["(\w+)"\]/g)].map((m) => m[1]!);
const kotlinKeys = [...kotlin.matchAll(/\w+\(args, "(\w+)"/g)].map(
  (m) => m[1]!
);

describe('the theme on both platforms', () => {
  it('Swift reads every key the JavaScript sends, and nothing else', () => {
    const sent = Object.keys(
      themeArgs({
        colors: { primary: '#0B5FFF' },
        darkColors: { primary: '#5C9DFF' },
        cornerRadius: 12,
        appearance: 'dark',
        fontFamily: 'Inter',
        fontWeights: [400, 700],
      }) ?? {}
    ).sort();
    expect(sent).toEqual([
      'appearance',
      'colors',
      'cornerRadius',
      'darkColors',
      'fontFamily',
      'fontWeights',
    ]);
    expect([...new Set(swiftKeys)].sort()).toEqual(sent);
  });

  it('Kotlin reads the same keys, except the weights, which the add-on reads from the font resource', () => {
    expect([...new Set(kotlinKeys)].sort()).toEqual(
      [...new Set(swiftKeys)].filter((key) => key !== 'fontWeights').sort()
    );
    expect(kotlin).not.toContain('"fontWeights"');
    expect(kotlin).toMatch(/fontWeights = emptyMap\(\)/);
    expect(kotlin).toMatch(/fontName = family/);
    expect(kotlin).toMatch(
      /getIdentifier\(name, "font", context\.packageName\)/
    );
  });

  it('both name the same seven colour tokens, in the same order', () => {
    const kotlinTokens = [
      ...kotlin.matchAll(/"(\w+)" to ClikgateMessageTheme\.(\w+)/g),
    ];
    expect(kotlinTokens.map((m) => m[1])).toEqual(TOKENS);
    // Each to the add-on's constant of the same name (onPrimary is ON_PRIMARY)
    for (const m of kotlinTokens) {
      expect(m[2]).toBe(m[1]!.replace(/([A-Z])/g, '_$1').toUpperCase());
    }
    const swiftTokens = [...swift.matchAll(/(\w+): color\("(\w+)"\)/g)];
    expect(swiftTokens.map((m) => m[2])).toEqual(TOKENS);
    for (const m of swiftTokens) expect(m[1]).toBe(m[2]);
  });

  it('light and dark colours reach each add-on in the form it takes them', () => {
    // Android: two maps, one for each appearance, as they were given
    expect(kotlin).toMatch(/colors = colors\(args, "colors"\),/);
    expect(kotlin).toMatch(/darkColors = colors\(args, "darkColors"\),/);
    // iOS: one colour for each token, whose light and dark versions the add-on reads. A colour
    // given for dark only is not passed on: alone it would be taken for the light colour, and
    // the message would be drawn in its dark colours on a light screen
    expect(swift).toMatch(
      /dynamic\(light: rgba\(light\[token\]\), dark: rgba\(dark\[token\]\)\)/
    );
    expect(swift).toMatch(
      /static func dynamic\(light: UIColor\?, dark: UIColor\?\) -> UIColor\? \{\s+guard let light = light else \{ return nil \}\s+guard let dark = dark else \{ return light \}\s+return UIColor \{ traits in traits\.userInterfaceStyle == \.dark \? dark : light \}\s+\}/
    );
    // No other way from a colour of the theme to the add-on
    expect(swift.match(/UIColor \{/g)).toHaveLength(1);
    expect(swift.match(/return dark\b/g)).toBeNull();
  });

  it('both read the same appearances, and system otherwise', () => {
    expect(standIn).toMatch(/case light, dark, system\n/);
    expect(kotlin).toMatch(/"light" -> ClikgateMessageTheme\.LIGHT/);
    expect(kotlin).toMatch(/"dark" -> ClikgateMessageTheme\.DARK/);
    expect(kotlin).toMatch(/else -> ClikgateMessageTheme\.SYSTEM/);
    expect(swift).toMatch(/ClikgateMessageTheme\.Appearance\(rawValue:/);
    expect(swift).toMatch(/appearance: appearance \?\? \.system/);
  });

  it('both take the corner radius between 0 and 64, and 12 when none is given', () => {
    expect(kotlin).toMatch(/coerceIn\(0\.0, 64\.0\)/);
    expect(kotlin).toMatch(/return 12f/);
    expect(swift).toMatch(/min\(64, max\(0, radius\)\)/);
    expect(swift).toMatch(/return 12\b/);
  });
});

describe('the Swift bridge and the add-on’s declarations', () => {
  const theme = standIn.slice(
    standIn.indexOf('public struct ClikgateMessageTheme'),
    standIn.indexOf('public struct ClikgateSetupStep')
  );
  const declared = labels(inside(theme, theme.indexOf('public init(') + 11));
  const call = swift.indexOf('return ClikgateMessageTheme(');
  const used = labels(
    inside(swift, call + 'return ClikgateMessageTheme'.length)
  );

  it('calls the initialiser with the labels it declares, in its order', () => {
    expect(declared).toEqual([
      'fontFamily',
      'fontWeights',
      ...TOKENS,
      'cornerRadius',
      'appearance',
    ]);
    expect(used).toEqual(declared);
  });

  it('sets the theme through the call the add-on declares', () => {
    expect(standIn).toContain(
      '@MainActor public static func setTheme(_ theme: ClikgateMessageTheme) {}'
    );
    expect(swift).toMatch(/ClikgateMessages\.setTheme\(theme\(args\)\)/);
  });

  it('is main-actor only, not public and not seen by Objective-C', () => {
    expect(swift).toMatch(/@MainActor\nenum ClikgateThemeRN \{/);
    expect(swift).toMatch(/static func apply\(_ args: \[String: Any\]\)/);
    expect(swift).not.toMatch(/\bpublic\b|@objc/);
  });
});

describe('what the theme glue may use', () => {
  it('Kotlin: the add-on, React Native and the platform, nothing else', () => {
    const imports = [...kotlin.matchAll(/^import (\S+)/gm)].map((m) => m[1]!);
    expect(imports.length).toBeGreaterThan(0);
    for (const name of imports) {
      expect([
        name,
        /^(com\.clikgate\.messages\.|com\.facebook\.react\.|android\.|java\.)/.test(
          name
        ),
      ]).toEqual([name, true]);
    }
    expect(kotlin).toMatch(/^internal object ThemeBridge \{/m);
    expect(kotlin).toMatch(
      /fun apply\(context: Context, args: ReadableMap\) \{\n\s+ClikgateMessages\.setTheme\(/
    );
  });

  it('Swift: the add-on, Foundation and UIKit, nothing else', () => {
    const imports = [...swift.matchAll(/^import (\S+)/gm)]
      .map((m) => m[1]!)
      .sort();
    expect(imports).toEqual(['ClikgateMessages', 'Foundation', 'UIKit']);
  });

  it('no thread, network call, file, timer, web view or reflection of its own; nothing is written to a log', () => {
    const forbidden =
      /\bThread\(|Executors\.|HttpURLConnection|OkHttp|URLSession|java\.io\.File|FileManager|Timer\b|Handler\(|DispatchQueue\.global|sleep\(|WebView|WKWebView|Class\.forName|NSClassFromString|performSelector|NSLog\(|print\(|Log\.[dweiv]\(|os_log/;
    for (const [name, source] of [
      ['ThemeBridge.kt', kotlin],
      ['ClikgateThemeRN.swift', swift],
    ] as const) {
      const hits = source.split('\n').filter((line) => forbidden.test(line));
      expect([name, hits]).toEqual([name, []]);
    }
  });

  it('the Clikgate SDK itself is never called: everything goes through the add-on', () => {
    expect(kotlin).not.toMatch(
      /com\.clikgate\.(?!messages\.|reactnative\.messages)/
    );
    expect(swift).not.toMatch(/import Clikgate\b|@_spi/);
  });
});
