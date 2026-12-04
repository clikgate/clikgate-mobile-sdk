import type { Options } from '../args';
import { EXIT } from '../constants';
import type { Deps } from '../setup';
import { signingCheck } from './check';
import { signingDev } from './dev';
import { signingInit } from './init';
import { signingHelpText } from './options';
import { signingRevoke } from './revoke';

/** `signing init | revoke | dev | check`. */
export async function runSigning(opts: Options, deps: Deps): Promise<number> {
  const action = opts.signing?.action ?? 'help';
  if (action === 'init') return signingInit(opts, deps);
  if (action === 'revoke') return signingRevoke(opts, deps);
  if (action === 'dev') return signingDev(opts, deps);
  if (action === 'check') return signingCheck(opts, deps);
  deps.ui.out(signingHelpText());
  return EXIT.OK;
}
