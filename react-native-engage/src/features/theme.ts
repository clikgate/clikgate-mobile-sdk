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
   * appearance too, unless `darkColors` gives them.
   */
  colors?: ClikgateMessageColors;
  /**
   * Colours in dark appearance. A token left out here keeps a neutral dark default (see `colors`
   * for the three that carry over). On iOS a token counts here only when `colors` gives it too.
   */
  darkColors?: ClikgateMessageColors;
  /** Corner radius of cards, sheets and buttons, in layout units, from 0 to 64. */
  cornerRadius?: number;
  /** `light` or `dark` always, or `system` to follow the phone's setting. */
  appearance?: 'light' | 'dark' | 'system';
  /**
   * Your app's font. On iOS its family name (for example `Inter`). On Android a font resource in
   * `res/font`: `Inter` finds `res/font/inter.ttf` or `res/font/inter.xml` (the name in lower
   * case, with `_` for anything but letters and digits). Messages use the phone's own font when
   * it can't be found.
   */
  fontFamily?: string;
  /**
   * The weights of that font your app has (multiples of 100 from 100 to 900), for example
   * `[400, 700]`. iOS only: on Android the weights come from the font resource itself.
   */
  fontWeights?: readonly number[];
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
    return Object.keys(out).length > 0 ? out : null;
  } catch {
    // Whatever the app passed (a getter that throws, a proxy), the theme is simply not used
    return null;
  }
}
