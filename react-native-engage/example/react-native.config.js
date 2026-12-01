const path = require('path');
const engage = require('../package.json');
const sdk = require('../../react-native/package.json');

// Links both packages from this checkout instead of node_modules, so native changes in their
// android and ios folders are picked up directly: this package (..) and the Clikgate SDK for
// React Native it needs (../../react-native).
const linked = (root) => ({
  root,
  platforms: {
    // Codegen needs both platforms listed explicitly for a library linked by path.
    ios: {},
    android: {},
  },
});

module.exports = {
  project: {
    ios: {
      automaticPodsInstallation: false,
    },
  },
  dependencies: {
    [sdk.name]: linked(path.join(__dirname, '..', '..', 'react-native')),
    [engage.name]: linked(path.join(__dirname, '..')),
  },
};
