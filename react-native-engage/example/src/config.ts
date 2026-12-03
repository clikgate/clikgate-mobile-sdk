/**
 * Example configuration from environment variables, inlined by Metro at bundle time
 * (babel-plugin-transform-inline-environment-variables, see babel.config.js):
 *
 *   CLIKGATE_SDK_KEY=cg_sdk_... \
 *   CLIKGATE_SIGNING_KEYS=cgpk_test_...,cgpk_live_...,cgpk_backup_... \
 *   CLIKGATE_API_BASE_URL=http://10.0.2.2:8000 \
 *   npx react-native start --reset-cache
 *
 * The signing keys are your organisation's public keys (`cgpk_...`), separated by commas. Without
 * one, in-app messages stay off and the status line on the home screen says `no_signing_keys`.
 */
const env = (value: string | undefined, fallback: string) =>
  value != null && value.length > 0 ? value : fallback;

export const ExampleConfig = {
  sdkKey: env(process.env.CLIKGATE_SDK_KEY, 'cg_sdk_example'),
  apiBaseUrl: env(process.env.CLIKGATE_API_BASE_URL, ''),
  signingKeys: env(process.env.CLIKGATE_SIGNING_KEYS, '')
    .split(',')
    .map((key) => key.trim())
    .filter((key) => key.length > 0),
};
