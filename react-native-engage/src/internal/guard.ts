import { say } from './log';

/**
 * Every step of this package that runs JavaScript on behalf of in-app messages, by name. Each one
 * runs inside the guard below; the fault tests break each of them in turn and fail for a step in
 * this list that no flow reaches. A new guarded step is a new entry here.
 */
export const GUARD_SITES = [
  // Calls the app makes
  'api.configure',
  'api.setTheme',
  'api.setLanguage',
  'api.setScreen',
  'api.setEnabled',
  'api.registerAction',
  'api.registerPaths',
  'api.setLocalVariables',
  'api.onMessageValues',
  'api.pair',
  'api.unpair',
  'api.checkSetup',
  'api.clearCache',
  'api.debugLog',
  'api.status',
  // Deciding whether in-app messages may run in this build, and telling whoever listens
  'gate.environment',
  'gate.listener',
  // The native module: a call, its answer, an event from it
  'native.call',
  'native.answer',
  'native.event',
  // A custom action: finding its handler, and the app's handler itself
  'action.dispatch',
  'action.handler',
  // The app's own values: taking the native add-on's question, and the app's function itself
  'values.ask',
  'values.handler',
  // A place: the app's own style for it, drawing its container, taking a height from the native
  // view, moving to it
  'place.style',
  'place.render',
  'place.height',
  'place.animation',
  'place.effect',
  // The overlay host
  'host.render',
] as const;

export type GuardSite = (typeof GUARD_SITES)[number];

/** Steps that run the app's own code: a failure there is the app's, and is never held against in-app messages. */
const APP_SITES: ReadonlySet<GuardSite> = new Set<GuardSite>([
  'action.handler',
  'values.handler',
  'place.style',
]);

/** Three failures of this package's own steps within ten minutes switch in-app messages off, natively too, until the app starts again. */
export const BREAKER_STRIKES = 3;
export const BREAKER_WINDOW_MS = 10 * 60 * 1000;

let strikes: number[] = [];
let open = false;
let failures = 0;
const listeners = new Set<() => void>();
let clock: () => number = Date.now;

/** What the test harness may do to a guarded step. */
export type FaultKind = 'throw' | 'reject';

interface Harness {
  /** Called when a guarded step is entered; throws to break it. */
  enter(site: GuardSite): void;
  /** Called with a guarded step's promise; may reject in its place. */
  settle<T>(site: GuardSite, value: Promise<T>): Promise<T>;
}

let harness: Harness | null = null;

/** The name of what was thrown, never its message: a message can carry anything. */
function nameOf(error: unknown): string {
  if (error instanceof Error) {
    return typeof error.name === 'string' && error.name.length > 0
      ? error.name.replace(/[^A-Za-z0-9_.]/g, '').slice(0, 40)
      : 'Error';
  }
  return typeof error;
}

/**
 * Records a failure of a guarded step. Never throws. A failure of the package's own steps is a
 * strike; the third within ten minutes opens the breaker.
 */
export function failed(site: GuardSite, error: unknown): void {
  try {
    failures++;
    say(`in-app messages: step ${site} failed (${nameOf(error)}).`);
    if (APP_SITES.has(site) || open) return;
    const now = clock();
    strikes = strikes.filter((at) => now - at < BREAKER_WINDOW_MS && at <= now);
    strikes.push(now);
    if (strikes.length < BREAKER_STRIKES) return;
    open = true;
    say(
      'Clikgate Engage: three failures in ten minutes. In-app messages are off until the app starts again.'
    );
    for (const listener of Array.from(listeners)) {
      try {
        listener();
      } catch {
        // A listener that fails here has nowhere left to go
      }
    }
  } catch {
    // Bookkeeping must never be the thing that breaks the app
  }
}

/**
 * Runs `run` and returns its result. Whatever it throws is recorded and swallowed, and `fallback`
 * is returned instead: nothing a guarded step does can reach the app.
 */
export function guard<T>(site: GuardSite, fallback: T, run: () => T): T {
  try {
    if (harness !== null) harness.enter(site);
    return run();
  } catch (error) {
    failed(site, error);
    return fallback;
  }
}

/**
 * The same for a step that answers later. The promise this returns never rejects: a rejection or a
 * throw is recorded and `fallback` is the answer.
 */
export function guardAsync<T>(
  site: GuardSite,
  fallback: T,
  run: () => Promise<T> | T
): Promise<T> {
  let pending: Promise<T>;
  try {
    if (harness !== null) harness.enter(site);
    pending = Promise.resolve(run());
    if (harness !== null) pending = harness.settle(site, pending);
  } catch (error) {
    failed(site, error);
    return Promise.resolve(fallback);
  }
  return pending.then(
    (value) => value,
    (error: unknown) => {
      failed(site, error);
      return fallback;
    }
  );
}

/** A callback that runs inside the guard: for everything handed to React Native or to a timer. */
export function guarded<A extends unknown[]>(
  site: GuardSite,
  run: (...args: A) => void
): (...args: A) => void {
  return (...args: A) => guard(site, undefined, () => run(...args));
}

/** True once three failures opened the breaker: until the app starts again. */
export function breakerOpen(): boolean {
  return open;
}

/** How many guarded steps failed since the app started (the app's own handlers included). */
export function failureCount(): number {
  return failures;
}

/** Told when the breaker opens. Returns the function that stops telling. */
export function onBreaker(listener: () => void): () => void {
  listeners.add(listener);
  return () => {
    listeners.delete(listener);
  };
}

/** Tests only: a harness that sees every guarded step, and the clock the breaker reads. */
export function setHarnessForTests(
  next: Harness | null,
  now?: () => number
): void {
  harness = next;
  clock = now ?? Date.now;
}

/** Tests only: as when the app has just started. */
export function resetGuardForTests(): void {
  strikes = [];
  open = false;
  failures = 0;
  listeners.clear();
  harness = null;
  clock = Date.now;
}
