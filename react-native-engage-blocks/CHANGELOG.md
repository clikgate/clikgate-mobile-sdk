# Changelog

## 3.2.0

- Released with `@clikgate/react-native-engage` 3.2.0, which it needs exactly; on iOS the package's own pod carries
  the blocks add-on 1.3.0; on Android `com.clikgate:clikgate-engage-blocks` 1.3.0. Nothing else changed.

## 3.1.0

- Released with `@clikgate/react-native-engage` 3.1.0, which it needs exactly; the native blocks add-ons are 1.2.0
  (`com.clikgate:clikgate-engage-blocks` 1.2.0, and on iOS the blocks add-on the package's own pod carries).
  Nothing else changed.

## 3.0.0

- First release: the Question and Reveal blocks of in-app messages for React Native and Expo, an optional add-on to
  `@clikgate/react-native-engage` 3.0.0. `installBlocks()` installs the native blocks add-ons
  (`com.clikgate:clikgate-engage-blocks` 1.1.0, and on iOS the blocks add-on 1.1.0 that the package's own pod
  carries), which draw the blocks; it returns
  `false`, and never throws, where they aren't in the build or aren't the version of Clikgate Engage.
- Always released with `@clikgate/react-native-engage`, in the same version, and needs exactly that version.
