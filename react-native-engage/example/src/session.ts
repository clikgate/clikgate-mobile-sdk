import type {
  ClikgateLocalVariable,
  ClikgateMessageValues,
} from '@clikgate/react-native-engage';

// The example's own "signed-in person", kept in memory as an app keeps its session. Its values
// fill messages on this phone only: nothing here is sent to Clikgate.

interface User {
  firstName: string;
  balance: number;
  tier: string;
}

/** How the example's function answers, so each case can be seen on a phone. */
export type AnswerMode = 'now' | 'after200' | 'after500' | 'throws' | 'number';

export const answerModes: readonly AnswerMode[] = [
  'now',
  'after200',
  'after500',
  'throws',
  'number',
];

export const answerLabels: Record<AnswerMode, string> = {
  now: 'At once',
  after200: 'After 200 ms (in time)',
  after500: 'After 500 ms (too late: fallbacks)',
  throws: 'Throws (fallbacks)',
  number: 'Balance as a number (its fallback)',
};

export const session: { user: User | null; answer: AnswerMode } = {
  user: null,
  answer: 'now',
};

export function signIn(): void {
  session.user = { firstName: 'Ada', balance: 12400, tier: 'Gold' };
}

export function signOut(): void {
  // Nothing to clear in Clikgate Engage: with nobody signed in the function returns nothing
  session.user = null;
}

/** The names the example's messages can use, named once at start (index.js). Never a value. */
export const localVariables: ClikgateLocalVariable[] = [
  { name: 'first_name', description: 'Customer first name' },
  { name: 'balance', description: 'Wallet balance, like ₦12,400' },
  { name: 'tier', description: 'Bronze, Silver or Gold' },
];

export function formatNaira(amount: number): string {
  return `₦${String(amount).replace(/\B(?=(\d{3})+(?!\d))/g, ',')}`;
}

function later<T>(ms: number, value: T): Promise<T> {
  return new Promise((resolve) => setTimeout(() => resolve(value), ms));
}

/**
 * Called just before a message that uses one of the names is drawn, with only that message's
 * names. Fast, with no side effects, and text only: 300 ms after the question the message shows
 * with its fallbacks for whatever hasn't come.
 */
export const messageValues: ClikgateMessageValues = (needed) => {
  const user = session.user;
  if (user === null) return undefined; // nobody signed in: the fallbacks show
  const values = {
    first_name: user.firstName,
    balance: needed.includes('balance') ? formatNaira(user.balance) : null,
    tier: user.tier,
  };
  switch (session.answer) {
    case 'after200':
      return later(200, values);
    case 'after500':
      return later(500, values);
    case 'throws':
      throw new Error('The example was set to fail');
    case 'number':
      // Not text, so it doesn't reach the message: format numbers yourself
      return { ...values, balance: user.balance as unknown as string };
    default:
      return values;
  }
};
