const PREFIX = '[Clikgate Engage] ';
const MOST = 40;

let said = new Set<string>();

/**
 * One line for the developer, once. Lines carry versions, step names and reason codes only: never
 * a message's words, a value, a signing key, a customer or a language code.
 */
export function say(line: string): void {
  if (said.has(line) || said.size >= MOST) return;
  said.add(line);
  try {
    console.warn(PREFIX + line);
  } catch {
    // A console that throws is not the app's problem
  }
}

/** Tests only: forgets what was said. */
export function resetLogForTests(): void {
  said = new Set<string>();
}
