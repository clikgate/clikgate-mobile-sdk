const path = require('path');
const { getDefaultConfig } = require('@react-native/metro-config');
const { withMetroConfig } = require('react-native-monorepo-config');

const engage = path.resolve(__dirname, '..');
const sdk = path.resolve(__dirname, '..', '..', 'react-native');

// Each package root is not a workspace root (npm, separate installs).
const linked = (config, root, condition) =>
  withMetroConfig(config, {
    root,
    dirname: __dirname,
    workspaces: [],
    conditions: [condition],
  });

/**
 * Resolves `@clikgate/react-native-engage` to ../src and `@clikgate/react-native` to
 * ../../react-native/src (the packages' sources), and keeps a single copy of react and
 * react-native (the example's).
 *
 * @type {import('metro-config').MetroConfig}
 */
const config = linked(
  linked(
    getDefaultConfig(__dirname),
    engage,
    'clikgate-react-native-engage-source'
  ),
  sdk,
  'clikgate-react-native-source'
);

// What the packages' sources import besides react and react-native (@babel/runtime) is found in
// this example's install, so neither package needs an install of its own to be bundled.
config.resolver.nodeModulesPaths = [path.join(__dirname, 'node_modules')];

module.exports = config;
