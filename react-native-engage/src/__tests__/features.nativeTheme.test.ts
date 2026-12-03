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
const hooks = read(
  'android',
  'src',
  'main',
  'java',
  'com',
  'clikgate',
  'reactnative',
  'messages',
  'EngageHooks.kt'
);
const swift = read('ios', 'ClikgateThemeRN.swift');
const swiftModule = read('ios', 'ClikgateMessagesRN.swift');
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
  /** Every key the JavaScript can send: with the font's files named, and with their usual names. */
  const sent = [
    ...new Set(
      [
        { fontFiles: { 400: 'Inter-Regular.ttf' } },
        { fontFiles: undefined },
      ].flatMap((files) =>
        Object.keys(
          themeArgs({
            colors: { primary: '#0B5FFF' },
            darkColors: { primary: '#5C9DFF' },
            cornerRadius: 12,
            appearance: 'dark',
            fontFamily: 'Inter',
            fontWeights: [400, 700],
            ...files,
          }) ?? {}
        )
      )
    ),
  ].sort();
  /** Android only: a React Native app's fonts are files there. iOS finds a font by its family's name. */
  const ANDROID_ONLY = ['fontFiles', 'fontLookup'];

  it('Swift reads every key the JavaScript sends but the two for Android’s font files, and nothing else', () => {
    expect(sent).toEqual([
      'appearance',
      'colors',
      'cornerRadius',
      'darkColors',
      'fontFamily',
      'fontFiles',
      'fontLookup',
      'fontWeights',
    ]);
    expect([...new Set(swiftKeys)].sort()).toEqual(
      sent.filter((key) => !ANDROID_ONLY.includes(key))
    );
    for (const key of ANDROID_ONLY) expect(swift).not.toContain(key);
  });

  it('Kotlin reads every key but the weights, which are the ones the font’s files give', () => {
    expect([...new Set(kotlinKeys)].sort()).toEqual(
      sent.filter((key) => key !== 'fontWeights')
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
    // Swift: each of the JavaScript's names with the add-on's own name for the token, which is
    // the same word in snake case (the one Android's constant holds)
    const swiftTokens = [...swift.matchAll(/^\s+\("(\w+)", "(\w+)"\),$/gm)];
    expect(swiftTokens.map((m) => m[1])).toEqual(TOKENS);
    for (const m of swiftTokens) {
      expect(m[2]).toBe(m[1]!.replace(/([A-Z])/g, '_$1').toLowerCase());
    }
    expect(swiftTokens.map((m) => m[2])).toContain('on_primary');
  });

  it('Android: the font is the files the app named, else a font resource of the family’s name, else the files named after the family', () => {
    expect(kotlin).toMatch(
      /val named = fontFiles\(context, map\(args, "fontFiles"\)\)\n\s+val resource = if \(family == null \|\| named\.isNotEmpty\(\)\) 0 else fontResource\(context, family\)\n\s+val files = if \(named\.isNotEmpty\(\) \|\| resource != 0\) named else fontFiles\(context, map\(args, "fontLookup"\)\)/
    );
    // The files are the ones in the app's own fonts folder, listed once, and nothing else is read
    expect(kotlin).toContain('private const val FONTS = "fonts"');
    expect(kotlin).toMatch(
      /val there = fontsThere \?: index\(context\.assets\.list\(FONTS\) \?: emptyArray\(\)\)\.also \{ fontsThere = it \}/
    );
    expect(kotlin.match(/\bassets\.\w+\(/g)).toEqual(['assets.list(']);
    expect(kotlin).not.toMatch(/\.open\(|createFromAsset|Typeface|InputStream/);
    // Only font files, by their names as the JavaScript writes them: no ending, lower case, letters
    // and digits only; of two with the same such name, the first in the alphabet
    expect(kotlin).toMatch(/for \(file in files\.sortedArray\(\)\) \{/);
    expect(kotlin).toMatch(
      /if \(ending != "ttf" && ending != "otf"\) continue/
    );
    expect(kotlin).toMatch(
      /for \(c in file\.substring\(0, dot\)\.lowercase\(Locale\.ROOT\)\) if \(c in 'a'\.\.'z' \|\| c in '0'\.\.'9'\) append\(c\)/
    );
    expect(kotlin).toMatch(
      /if \(key\.isNotEmpty\(\) && !out\.containsKey\(key\)\) out\[key\] = file/
    );
    // For each weight, the first name that is a file there, as a path inside the app's assets
    expect(kotlin).toMatch(
      /for \(weight in 100\.\.900 step 100\) \{\s+for \(name in wanted\(weight\)\) \{\s+val file = there\[name\] \?: continue\s+out\[weight\] = "\$FONTS\/\$file"\s+break\s+\}\s+\}/
    );
    expect(kotlin).toMatch(
      /pick\(there\) \{ weight -> names\(wanted, weight\.toString\(\)\) \}/
    );
    // And they reach the add-on through its call for hosts, in the one file that makes those calls
    expect(hooks).toMatch(
      /fun fontFiles\(files: Map<Int, String>, name: String\?\) \{\s+ClikgateMessagesHost\.setFontFiles\(files, name\)\s+\}/
    );
  });

  it('the JavaScript and Android compare a file’s name the same way', () => {
    // What the JavaScript sends for a name is what Android makes of the file's name
    const js = readFileSync(join(ROOT, 'src', 'features', 'theme.ts'), 'utf8');
    expect(js).toMatch(
      /return name\s+\.replace\(\/\\\.\(ttf\|otf\)\$\/i, ''\)\s+\.toLowerCase\(\)\s+\.replace\(\/\[\^a-z0-9\]\/g, ''\);/
    );
    const args = themeArgs({
      fontFiles: { 400: 'Inter_18pt-Regular.TTF', 700: 'Ínter Böld.otf' },
    }) as { fontFiles: Record<string, string[]> };
    expect(args.fontFiles).toEqual({
      '400': ['inter18ptregular'],
      // Letters outside a to z are left out on both sides
      '700': ['nterbld'],
    });
  });

  it('light and dark colours reach each add-on as the app gave them: a colour given for dark only is used in dark only', () => {
    // Android: two maps, one for each appearance
    expect(kotlin).toMatch(/colors = colors\(args, "colors"\),/);
    expect(kotlin).toMatch(/darkColors = colors\(args, "darkColors"\),/);
    // iOS: the same two, by the add-on's token, through its call for wrappers
    expect(swift).toMatch(
      /EngageHooks\.theme\(theme\(args\), light: colors\(args\["colors"\]\), dark: colors\(args\["darkColors"\]\)\)/
    );
    expect(swiftModule).toMatch(
      /static func theme\(_ theme: ClikgateMessageTheme, light: \[String: UIColor\], dark: \[String: UIColor\]\) \{\s+ClikgateMessages\.setTheme\(theme, light: light, dark: dark\)\s+\}/
    );
    // A colour is under its own appearance and nowhere else: no colour is made of two, and none
    // of the theme's own colour fields is filled in
    expect(swift).toMatch(
      /for \(name, token\) in tokens \{\s+if let color = rgba\(given\[name\]\) \{ out\[token\] = color \}\s+\}/
    );
    expect(swift).not.toMatch(/UIColor \{|userInterfaceStyle|dynamic/);
    expect(swift).not.toMatch(
      /\b(primary|secondary|surface|text|accent|onPrimary|muted):/
    );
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
    // The glue fills in everything but the colours, which go by token (see above)
    expect(used).toEqual(declared.filter((label) => !TOKENS.includes(label)));
    expect(used).toEqual([
      'fontFamily',
      'fontWeights',
      'cornerRadius',
      'appearance',
    ]);
  });

  it('sets the theme through the call the add-on declares for wrappers, in the one place for such calls', () => {
    expect(standIn).toMatch(
      /@_spi\(ClikgateWrapper\) @MainActor\s+public static func setTheme\(_ theme: ClikgateMessageTheme, light: \[String: UIColor\], dark: \[String: UIColor\]\) \{\}/
    );
    expect(swift).not.toContain('ClikgateMessages.setTheme(');
    expect(swiftModule.match(/ClikgateMessages\.setTheme\(/g)).toHaveLength(1);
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
    // One way to the add-on's theme, and the font's files are given just before it
    expect(kotlin).toMatch(
      /EngageHooks\.fontFiles\(files, if \(files\.isEmpty\(\)\) null else family\)\n\s+ClikgateMessages\.setTheme\(theme\(args, family, resource\)\)/
    );
    expect(kotlin.match(/ClikgateMessages\.setTheme\(/g)).toHaveLength(1);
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
