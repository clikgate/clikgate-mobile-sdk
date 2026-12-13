import { failed, guard } from './guard';
import { say } from './log';
import { VALUES_EVENT, listenTo, tellValues } from './native';

/**
 * One of your app's own variables, for your team to use in messages as `{{name}}` (for example
 * `first_name`). Names are shared with Clikgate; values stay on this device and are never sent to
 * Clikgate.
 */
export interface ClikgateLocalVariable {
  /** A letter, then up to 39 letters, digits or `_`. */
  readonly name: string;
  /** What it holds, in a few words, for your team. Never put a value in it. */
  readonly description?: string | null;
}

/** What `onMessageValues` may answer: a value for each name it has now, by name. */
export type ClikgateMessageValuesAnswer =
  Readonly<Record<string, string | null | undefined>> | null | undefined | void;

/**
 * Gives the values of your app's own variables for a message about to be drawn. Names are shared
 * with Clikgate; values stay on this device and are never sent to Clikgate.
 */
export type ClikgateMessageValues = (
  needed: readonly string[]
) => ClikgateMessageValuesAnswer | Promise<ClikgateMessageValuesAnswer>;

/** The names and descriptions as they cross to the native add-on: two lists of the same length. */
export interface VariableLists {
  readonly names: string[];
  /** Empty text where a variable has no description. */
  readonly descriptions: string[];
}

/** A variable's name: a letter, then up to 39 letters, digits or `_`. */
export const VARIABLE_NAME = /^[A-Za-z][A-Za-z0-9_]{0,39}$/;

const MOST_VARIABLES = 200;
const LONGEST_DESCRIPTION = 200;
/**
 * The most of one value that crosses to the native add-on, which then cleans it and cuts it to
 * what a message may show (60 characters at most).
 */
const LONGEST_VALUE = 1000;
/**
 * How many answers of the app's function may be outstanding. Past that the function isn't called
 * again until one of them came: a function that never answers is asked a few times, not for ever.
 */
export const MOST_WAITING = 8;

let source: ClikgateMessageValues | null = null;
let stopListening: (() => void) | null = null;
let waiting = 0;

/**
 * The variables' names and descriptions as given, each name once: only what has the form of a
 * name leaves this function. Null when `given` isn't a list.
 */
export function variableLists(given: unknown): VariableLists | null {
  if (!Array.isArray(given)) return null;
  const names: string[] = [];
  const descriptions: string[] = [];
  let left = false;
  for (const item of given) {
    if (names.length >= MOST_VARIABLES) break;
    const said =
      typeof item === 'object' && item !== null
        ? (item as { name?: unknown; description?: unknown })
        : {};
    const name = said.name;
    if (typeof name !== 'string' || !VARIABLE_NAME.test(name)) {
      left = true;
      continue;
    }
    if (names.includes(name)) continue;
    const about = said.description;
    names.push(name);
    descriptions.push(
      typeof about === 'string'
        ? about.trim().slice(0, LONGEST_DESCRIPTION)
        : ''
    );
  }
  if (left) {
    say(
      "Clikgate Engage: setLocalVariables left out a name that isn't one " +
        '(a letter, then up to 39 letters, digits or _).'
    );
  }
  return { names, descriptions };
}

/** Keeps the app's function (null: none). */
export function keepSource(given: unknown): void {
  source =
    typeof given === 'function' ? (given as ClikgateMessageValues) : null;
}

/** True while the app has given a function for its values. */
export function hasSource(): boolean {
  return source !== null;
}

/** The names the native add-on asks for; anything else it sent is left out. */
function namesOf(given: unknown): string[] {
  const out: string[] = [];
  if (!Array.isArray(given)) return out;
  for (const item of given) {
    if (out.length >= MOST_VARIABLES) break;
    if (
      typeof item === 'string' &&
      VARIABLE_NAME.test(item) &&
      !out.includes(item)
    ) {
      out.push(item);
    }
  }
  return out;
}

/**
 * What crosses to the native add-on of the app's answer: for the names that were asked for, the
 * values that are text. Everything else stays here (a name that wasn't asked for, a number, an
 * object). Reading the answer is the app's own code too: it may be anything.
 */
function textFor(
  answer: unknown,
  needed: readonly string[]
): Record<string, string> {
  const none: Record<string, string> = {};
  if (typeof answer !== 'object' || answer === null || Array.isArray(answer)) {
    return none;
  }
  return guard('values.handler', none, () => {
    const out: Record<string, string> = {};
    let other = false;
    for (const name of needed) {
      if (!Object.prototype.hasOwnProperty.call(answer, name)) continue;
      const value: unknown = (answer as Record<string, unknown>)[name];
      if (typeof value === 'string') {
        out[name] =
          value.length > LONGEST_VALUE ? value.slice(0, LONGEST_VALUE) : value;
      } else if (value !== null && value !== undefined) {
        other = true;
      }
    }
    if (other) {
      say(
        "Clikgate Engage: onMessageValues gave a value that isn't text; its fallback shows. " +
          'Give every value as text.'
      );
    }
    return out;
  });
}

const THREW = Symbol('threw');

/**
 * The native add-on is about to draw a message that uses some of the app's variables, and asks
 * for their values now. The app's function is the app's own code: it runs inside the guard, and
 * whatever it throws (now or later, from a promise) stays here. The native add-on is always
 * answered, exactly once per question, with what the function gave or with nothing, so it never
 * waits for an answer that can't come; how long it waits (300 ms) and what it does with a value
 * are its own. Nothing of an answer is kept here.
 */
export function askedForValues(event: unknown): void {
  guard('values.ask', undefined, () => {
    const said =
      typeof event === 'object' && event !== null
        ? (event as { ask?: unknown; needed?: unknown })
        : {};
    const ask = said.ask;
    if (typeof ask !== 'number' || !Number.isInteger(ask) || ask < 1) {
      throw new TypeError('event');
    }
    const needed = namesOf(said.needed);
    const handler = source;
    if (handler === null || needed.length === 0 || waiting >= MOST_WAITING) {
      return tellValues(ask, {});
    }
    const result = guard<unknown>('values.handler', THREW, () =>
      handler(needed.slice())
    );
    if (result === THREW) return tellValues(ask, {});
    waiting++;
    // A plain answer and a promise's go the same way, once: a promise settles once, and a
    // thenable that throws is a rejection
    Promise.resolve(result).then(
      (given: unknown) => {
        waiting--;
        tellValues(ask, textFor(given, needed));
      },
      (error: unknown) => {
        waiting--;
        failed('values.handler', error);
        tellValues(ask, {});
      }
    );
  });
}

/** Starts listening for the native add-on's questions (once). */
export function listenForValues(): void {
  if (stopListening === null) {
    stopListening = listenTo(VALUES_EVENT, askedForValues);
  }
}
