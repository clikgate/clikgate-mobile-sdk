import {
  BRIDGE,
  BRIDGE_OLDEST,
  CLIKGATE_SDK_BELOW,
  CLIKGATE_SDK_MIN,
  VERSION,
} from '../version';

const PARTS = 4;
const OFF = ' In-app messages are off.';

/**
 * The numbers of a version: up to four, separated by dots, before any `-` or `+`
 * (`3.2.0-beta.1` reads as 3.2.0, and 3.2 as 3.2.0). Null for anything else. The native add-ons
 * and Clikgate read versions the same way.
 */
export function versionNumbers(version: unknown): number[] | null {
  if (typeof version !== 'string' || version.length === 0) return null;
  if (version.length > 40) return null;
  const out: number[] = [0, 0, 0, 0];
  let part = 0;
  let digits = 0;
  for (let i = 0; i < version.length; i++) {
    const c = version.charCodeAt(i);
    if (c >= 48 && c <= 57) {
      if (++digits > 6) return null;
      out[part] = out[part]! * 10 + (c - 48);
    } else if (c === 46) {
      if (digits === 0 || ++part >= PARTS) return null;
      digits = 0;
    } else if (c === 45 || c === 43) {
      return digits === 0 ? null : out;
    } else {
      return null;
    }
  }
  return digits === 0 ? null : out;
}

/** True when version `a` comes before version `b`, number by number. A version that can't be read comes before none. */
export function before(a: unknown, b: unknown): boolean {
  const x = versionNumbers(a);
  const y = versionNumbers(b);
  if (x === null || y === null) return false;
  for (let i = 0; i < PARTS; i++) {
    if (x[i] !== y[i]) return x[i]! < y[i]!;
  }
  return false;
}

/** A version as it may be written into a log line: digits, letters, dots and dashes only. */
function shown(version: string): string {
  return version.replace(/[^0-9A-Za-z.+-]/g, '').slice(0, 20);
}

export type SdkProblem = 'sdk_missing' | 'sdk_too_old' | 'sdk_too_new';

/**
 * Whether this release works with the Clikgate SDK (`@clikgate/react-native`) `version` found in
 * the app: null when it does, else the reason and the one line for the log. `undefined`: the
 * package isn't in the app. Any other value that isn't a version: a release too old to say.
 */
export function sdkProblem(
  version: unknown
): { reason: SdkProblem; line: string } | null {
  const needs = `Clikgate Engage ${VERSION} needs the Clikgate SDK (@clikgate/react-native) ${CLIKGATE_SDK_MIN} or later`;
  if (version === undefined) {
    return {
      reason: 'sdk_missing',
      line: `${needs}; it isn't in this app.${OFF}`,
    };
  }
  if (typeof version !== 'string' || versionNumbers(version) === null) {
    return { reason: 'sdk_too_old', line: `${needs}.${OFF}` };
  }
  if (before(version, CLIKGATE_SDK_MIN)) {
    return {
      reason: 'sdk_too_old',
      line: `${needs}; this app has ${shown(version)}.${OFF}`,
    };
  }
  if (!before(version, CLIKGATE_SDK_BELOW)) {
    return {
      reason: 'sdk_too_new',
      line:
        `Clikgate Engage ${VERSION} works with Clikgate SDK (@clikgate/react-native) versions before ` +
        `${CLIKGATE_SDK_BELOW}; this app has ${shown(version)}. Update Clikgate Engage.${OFF}`,
    };
  }
  return null;
}

/**
 * Whether this JavaScript can talk to the native code in the app. `info` is what the native
 * module said about itself. Null when it can, else the one line for the log.
 */
export function bridgeProblem(info: unknown): string | null {
  const said =
    typeof info === 'object' && info !== null
      ? (info as { bridge?: unknown; version?: unknown })
      : {};
  const bridge = said.bridge;
  if (
    typeof bridge === 'number' &&
    Number.isInteger(bridge) &&
    bridge >= BRIDGE_OLDEST &&
    bridge <= BRIDGE
  ) {
    return null;
  }
  const native =
    typeof said.version === 'string' && versionNumbers(said.version) !== null
      ? ` (${shown(said.version)})`
      : '';
  return (
    `Clikgate Engage: the native code in this app${native} and its JavaScript (${VERSION}) ` +
    `don't go together. Rebuild the app with the same @clikgate/react-native-engage.${OFF}`
  );
}
