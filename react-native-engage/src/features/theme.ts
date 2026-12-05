/**
 * Colours for messages, as text: `#RGB`, `#RRGGBB` or `#RRGGBBAA` (the last two digits are the
 * opacity), in any letter case. Every token is optional: one you leave out keeps a neutral
 * default, the one the dashboard's previews use.
 */
export interface ClikgateMessageColors {
  /** Buttons and other main elements. */
  primary?: string;
  /** Second buttons and quieter elements. */
  secondary?: string;
  /** The message's background. */
  surface?: string;
  /** The message's text. */
  text?: string;
  /** Highlights: badges, a word in a title, the dots of a carousel. */
  accent?: string;
  /** Text and icons drawn on `primary`. */
  onPrimary?: string;
  /** Small print and other quiet text. */
  muted?: string;
}

/**
 * How in-app messages look in your app, so a message reads as part of your own screens: your
 * colours, corner radius and appearance for the messages your team sets to "Match my app", and
 * your font for every message. Everything is optional; what you leave out keeps its default.
 * Pass it to `ClikgateMessages.configure({ theme })`, or later to
 * `ClikgateMessages.setTheme(theme)`.
 *
 * ```ts
 * const theme: ClikgateMessageTheme = {
 *   colors: { primary: '#0B5FFF', surface: '#FFFFFF', text: '#111111' },
 *   darkColors: { primary: '#5C9DFF', surface: '#121212', text: '#F2F2F2' },
 *   cornerRadius: 12,
 *   appearance: 'system',
 *   fontFamily: 'Inter',
 *   fontWeights: [400, 600, 700],
 * };
 * ```
 *
 * A value that isn't one of those described here is left out, and the rest still apply.
 */
export interface ClikgateMessageTheme {
  /**
   * Colours in light appearance. Your `primary`, `secondary` and `accent` are used in dark
   * appearance too, unless `darkColors` gives them. When your `primary` is used that way, the
   * text on it (`onPrimary`) goes with it, unless `darkColors` gives `primary` or `onPrimary`.
   */
  colors?: ClikgateMessageColors;
  /**
   * Colours in dark appearance. A token left out here keeps a neutral dark default (see `colors`
   * for the three that carry over).
   */
  darkColors?: ClikgateMessageColors;
  /** Corner radius of cards, sheets and buttons, in layout units, from 0 to 64. */
  cornerRadius?: number;
  /** `light` or `dark` always, or `system` to follow the phone's setting. */
  appearance?: 'light' | 'dark' | 'system';
  /**
   * Your app's font, by its family name (for example `Inter`). iOS finds it among the fonts your
   * app includes. Android looks for it in this order: the files you name in `fontFiles`; a font
   * resource of that name (`res/font/inter.ttf` or `res/font/inter.xml`); the files in your
   * app's `assets/fonts` that are named after it (`Inter-Regular.ttf`, `Inter-SemiBold.otf`,
   * `Inter_700Bold.ttf`). Messages use the phone's own font when it can't be found.
   */
  fontFamily?: string;
  /**
   * The weights of that font your app has (multiples of 100 from 100 to 900), for example
   * `[400, 700]`. iOS only: on Android the weights are the ones the font's files give.
   */
  fontWeights?: readonly number[];
  /**
   * Android only: your font's files in your app's `assets/fonts`, by weight, each by its file
   * name, with or without `.ttf` or `.otf`: `{ 400: 'Inter-Regular', 700: 'Inter-Bold' }`. Give
   * it when the files aren't named after the family and a weight (see `fontFamily`), and give
   * `fontFamily` with it: that is the name Clikgate shows for your font. Names are compared
   * without regard to letter case, spaces, `-` and `_`.
   */
  fontFiles?: Readonly<Record<number, string>>;
}

/**
 * The font weights, each with the words a font file's name usually has for it (as names are
 * compared: lower case, letters and digits only). The empty word is the family's name alone.
 */
function weightWords(): ReadonlyArray<readonly [number, readonly string[]]> {
  return [
    [100, ['thin', 'hairline']],
    [200, ['extralight', 'ultralight']],
    [300, ['light']],
    [400, ['regular', '', 'normal', 'book']],
    [500, ['medium']],
    [600, ['semibold', 'demibold']],
    [700, ['bold']],
    [800, ['extrabold', 'ultrabold']],
    [900, ['black', 'heavy']],
  ];
}

/** A font file's name as names are compared: without `.ttf` or `.otf`, lower case, letters and digits only. */
function fileKey(name: string): string {
  return name
    .replace(/\.(ttf|otf)$/i, '')
    .toLowerCase()
    .replace(/[^a-z0-9]/g, '');
}

/** The colour tokens a theme may set, in the order they are written out. */
function colorTokens(): readonly (keyof ClikgateMessageColors)[] {
  return [
    'primary',
    'secondary',
    'surface',
    'text',
    'accent',
    'onPrimary',
    'muted',
  ];
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

/** A colour as `#RRGGBB` or `#RRGGBBAA` in upper case, or null when `value` isn't one. */
function color(value: unknown): string | null {
  if (typeof value !== 'string') return null;
  if (!/^#([0-9a-f]{3}|[0-9a-f]{6}|[0-9a-f]{8})$/i.test(value)) return null;
  const digits = value.slice(1).toUpperCase();
  if (digits.length !== 3) return `#${digits}`;
  return `#${digits
    .split('')
    .map((digit) => digit + digit)
    .join('')}`;
}

/** The colour tokens of `value` that are colours; null when none is. */
function colors(value: unknown): Record<string, string> | null {
  if (!isRecord(value)) return null;
  const out: Record<string, string> = {};
  let any = false;
  for (const token of colorTokens()) {
    const written = color(value[token]);
    if (written === null) continue;
    out[token] = written;
    any = true;
  }
  return any ? out : null;
}

function cornerRadius(value: unknown): number | null {
  if (typeof value !== 'number' || !Number.isFinite(value)) return null;
  // Math.max also turns -0 into 0
  return Math.min(64, Math.max(0, value));
}

function appearance(value: unknown): 'light' | 'dark' | 'system' | null {
  return value === 'light' || value === 'dark' || value === 'system'
    ? value
    : null;
}

function fontFamily(value: unknown): string | null {
  if (typeof value !== 'string') return null;
  const name = value.trim();
  return name.length >= 1 && name.length <= 100 ? name : null;
}

/**
 * The font weights in `value`, each once, from light to heavy; null when there is none. Only the
 * first 100 entries are read: there are nine weights.
 */
function fontWeights(value: unknown): number[] | null {
  if (!Array.isArray(value)) return null;
  const out: number[] = [];
  const end = Math.min(value.length, 100);
  for (let at = 0; at < end; at++) {
    const weight: unknown = value[at];
    if (
      typeof weight === 'number' &&
      Number.isInteger(weight) &&
      weight >= 100 &&
      weight <= 900 &&
      weight % 100 === 0 &&
      !out.includes(weight)
    ) {
      out.push(weight);
    }
  }
  return out.length > 0 ? out.sort((a, b) => a - b) : null;
}

/**
 * The font files the app names, by weight: for each weight the one name to look for, as names
 * are compared. Null when none is usable. A name with a folder in it isn't one: the files are in
 * the app's own fonts folder.
 */
function fontFiles(value: unknown): Record<string, string[]> | null {
  if (!isRecord(value)) return null;
  const out: Record<string, string[]> = {};
  let any = false;
  for (const [weight] of weightWords()) {
    const name: unknown = value[weight];
    if (typeof name !== 'string' || name.length > 200) continue;
    if (name.includes('/') || name.includes('\\')) continue;
    const key = fileKey(name);
    if (key.length === 0) continue;
    out[weight] = [key];
    any = true;
  }
  return any ? out : null;
}

/**
 * The names the files of the font `family` usually have in an app, by weight, as names are
 * compared and in the order they are looked for: the family and the weight's word
 * (`Inter-Bold`), then with the weight's number before the word (`Inter_700Bold`), then the
 * number alone (`Inter-700`). For 400 the family's name alone is one of them. Null when the
 * family's name has no letter or digit.
 */
function fontLookup(family: string): Record<string, string[]> | null {
  const base = fileKey(family);
  if (base.length === 0) return null;
  const out: Record<string, string[]> = {};
  for (const [weight, words] of weightWords()) {
    const names: string[] = [];
    for (const word of words) names.push(base + word, base + weight + word);
    if (!names.includes(base + weight)) names.push(base + weight);
    out[weight] = names;
  }
  return out;
}

/**
 * A theme as the native add-ons take it: plain values only, each one checked. Colours come out as
 * upper-case `#RRGGBB` or `#RRGGBBAA`, the corner radius between 0 and 64, the font weights
 * sorted. A value that isn't usable is left out, and so is a key with nothing left in it.
 * Returns null when nothing usable is left at all (or `theme` isn't an object). Never throws.
 */
export function themeArgs(theme: unknown): Record<string, unknown> | null {
  try {
    if (!isRecord(theme)) return null;
    const out: Record<string, unknown> = {};
    const light = colors(theme.colors);
    if (light !== null) out.colors = light;
    const dark = colors(theme.darkColors);
    if (dark !== null) out.darkColors = dark;
    const radius = cornerRadius(theme.cornerRadius);
    if (radius !== null) out.cornerRadius = radius;
    const mode = appearance(theme.appearance);
    if (mode !== null) out.appearance = mode;
    const family = fontFamily(theme.fontFamily);
    if (family !== null) out.fontFamily = family;
    const weights = fontWeights(theme.fontWeights);
    if (weights !== null) out.fontWeights = weights;
    // Android keeps a React Native app's fonts as files: the ones the app names, or else the names
    // the family's files usually have, for the native side to look for
    const files = fontFiles(theme.fontFiles);
    if (files !== null) {
      out.fontFiles = files;
    } else if (family !== null) {
      const lookup = fontLookup(family);
      if (lookup !== null) out.fontLookup = lookup;
    }
    return Object.keys(out).length > 0 ? out : null;
  } catch {
    // Whatever the app passed (a getter that throws, a proxy), the theme is simply not used
    return null;
  }
}
