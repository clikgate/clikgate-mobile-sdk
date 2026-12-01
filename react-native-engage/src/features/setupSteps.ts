/** One step of "Check my setup", by name, and whether it passed. */
export interface WrapperStep {
  name: string;
  passed: boolean;
}

/**
 * The React Native side's steps, in the order the package checks them when the app calls
 * `configure`:
 *
 * - `react_native_platform`: the app runs on Android or iOS.
 * - `new_architecture`: the app runs React Native's New Architecture.
 * - `engage_native_code`: the native code of this package is in the build.
 * - `clikgate_sdk`: the Clikgate SDK (`@clikgate/react-native`) is installed, in a version this
 *   release works with.
 * - `engage_bridge`: the native code in the build and this JavaScript are from the same release.
 * - `signing_keys`: `configure` was given a public signing key.
 * - `engage_started`: `configure` was called and the native add-on started.
 * - `enabled`: the app hasn't switched in-app messages off.
 * - `healthy`: the package's JavaScript side hasn't switched itself off after repeated failures.
 */
function stepNames(): readonly string[] {
  return [
    'react_native_platform',
    'new_architecture',
    'engage_native_code',
    'clikgate_sdk',
    'engage_bridge',
    'signing_keys',
    'engage_started',
    'enabled',
    'healthy',
  ];
}

/**
 * For each reason in-app messages are off: the step that failed, and how many steps before it
 * the status proves passed.
 */
function failingStep(
  reason: unknown
): { failed: string; after: number } | null {
  switch (reason) {
    case 'unsupported_platform':
      return { failed: 'react_native_platform', after: 0 };
    case 'old_architecture':
      return { failed: 'new_architecture', after: 1 };
    case 'not_linked':
      return { failed: 'engage_native_code', after: 2 };
    case 'sdk_missing':
    case 'sdk_too_old':
    case 'sdk_too_new':
      return { failed: 'clikgate_sdk', after: 3 };
    case 'native_mismatch':
      return { failed: 'engage_bridge', after: 4 };
    case 'no_signing_keys':
      return { failed: 'signing_keys', after: 5 };
    case 'native_refused':
      return { failed: 'engage_started', after: 6 };
    // Before `configure` the build hasn't been looked at, so nothing before this step is known
    case 'not_configured':
      return { failed: 'engage_started', after: 0 };
    case 'disabled':
      return { failed: 'enabled', after: 7 };
    // The breaker is looked at right after the build: what `configure` did isn't known then
    case 'circuit_open':
      return { failed: 'healthy', after: 5 };
    default:
      return null;
  }
}

/**
 * The React Native side's steps of "Check my setup", from `ClikgateMessages.status()` alone.
 *
 * Only what the status proves is listed: the steps that passed, then the one that failed, last.
 * A step the status says nothing about is left out (it isn't a failure). So:
 *
 * - while in-app messages are on, all nine steps are listed as passed;
 * - while they are off, the steps before the failing one (those the package checked first), then
 *   the failing step;
 * - before `configure` (`not_configured`) the build hasn't been looked at yet: only
 *   `engage_started` is listed, as failed;
 * - after repeated failures (`circuit_open`) the five checks of the build are listed as passed,
 *   then `healthy` as failed; the keys and the start aren't known then;
 * - a reason this release doesn't know, or a status that isn't one, lists nothing.
 *
 * Never throws.
 */
export function wrapperSteps(status: {
  on: boolean;
  reason: string | null;
}): Array<{ name: string; passed: boolean }> {
  try {
    if (typeof status !== 'object' || status === null) return [];
    const names = stepNames();
    if (status.on === true) {
      return names.map((name) => ({ name, passed: true }));
    }
    const step = failingStep(status.reason);
    if (step === null) return [];
    const out: WrapperStep[] = names
      .slice(0, step.after)
      .map((name) => ({ name, passed: true }));
    out.push({ name: step.failed, passed: false });
    return out;
  } catch {
    // A status that can't be read proves nothing
    return [];
  }
}
