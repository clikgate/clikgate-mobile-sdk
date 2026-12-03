const path = require('path');
const { getConfig } = require('react-native-builder-bob/babel-config');

const engage = path.resolve(__dirname, '..');
const sdk = path.resolve(__dirname, '..', '..', 'react-native');

// Each package's sources are compiled the way its published build is.
const linked = (config, root) =>
  getConfig(config, { root, pkg: require(path.join(root, 'package.json')) });

module.exports = linked(
  linked(
    {
      presets: ['module:@react-native/babel-preset'],
      plugins: [
        // CLIKGATE_* environment variables are inlined at bundle time (see src/config.ts).
        // Restart Metro with --reset-cache after changing them.
        [
          'transform-inline-environment-variables',
          {
            include: [
              'CLIKGATE_SDK_KEY',
              'CLIKGATE_API_BASE_URL',
              'CLIKGATE_SIGNING_KEYS',
            ],
          },
        ],
      ],
    },
    engage
  ),
  sdk
);
