# Changelog

## 3.0.0 (unreleased)

- First release: the Question and Reveal blocks of in-app messages for React Native and Expo, an optional add-on to
  `@clikgate/react-native-engage` 3.0.0. `installBlocks()` installs the native blocks add-ons
  (`com.clikgate:clikgate-engage-blocks` 1.1.0, and on iOS the blocks add-on 1.1.0 that the package's own pod
  carries), which draw the blocks; it returns
  `false`, and never throws, where they aren't in the build or aren't the version of Clikgate Engage.
- Always released with `@clikgate/react-native-engage`, in the same version, and needs exactly that version.
