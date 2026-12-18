const path = require('path');
const engage = require('../package.json');
const sdk = require('../../react-native/package.json');

// Links both packages from this checkout instead of node_modules, so native changes in their
// android and ios folders are picked up directly: this package (..) and the Clikgate SDK for
// React Native it needs (../../react-native).
//
// CLIKGATE_MEASURE_WITHOUT=1 leaves this package's native code out: the build the package's size
// is measured against (../scripts/measure_glue_android.py).
const withEngage = process.env.CLIKGATE_MEASURE_WITHOUT !== '1';
// CLIKGATE_WITH_BLOCKS=1 also links the Question and Reveal blocks package (../../react-native-engage-blocks), so
// its native glue and the blocks add-on it carries are compiled too. The size measurement leaves it out.
const blocks = require('../../react-native-engage-blocks/package.json');
const withBlocks = withEngage && process.env.CLIKGATE_WITH_BLOCKS === '1';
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
    ...(withEngage
      ? { [engage.name]: linked(path.join(__dirname, '..')) }
      : {}),
    ...(withBlocks
      ? {
          [blocks.name]: linked(
            path.join(__dirname, '..', '..', 'react-native-engage-blocks')
          ),
        }
      : {}),
  },
};
