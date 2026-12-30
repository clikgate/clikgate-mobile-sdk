# @clikgate/react-native-engage-guidance

Tooltips, coach marks and spotlights of Clikgate in-app messages, for React Native and Expo: an optional add-on to
[`@clikgate/react-native-engage`](https://www.npmjs.com/package/@clikgate/react-native-engage).

- **Tooltip**: a small bubble pointing at one element of a screen.
- **Coach marks**: a short guided tour of several tooltips in order, with Next, Back and Skip.
- **Spotlight**: the screen dims and one element is lit up with a short explanation.

They are drawn by the native guidance add-ons for Android (`com.clikgate:clikgate-engage-guidance`) and iOS (carried by
this package's pod), like every other part of a message. This package brings them into your app, installs them and
lets you mark the elements they may point at. Apps without it carry none of their code and are never sent these
messages.

Widgets (banners, carousels, grids of tiles, story rows, progress cards) need no add-on: they fill the places you
already put on your screens with `<ClikgatePlace>` from `@clikgate/react-native-engage`.

## Requirements

- `@clikgate/react-native-engage` set up as its guide says, in **the same version** as this package.
- React Native 0.76 or later with the New Architecture. Expo: a development build or `npx expo prebuild`.

## Install

```sh
npm install @clikgate/react-native-engage-guidance@3.1.0
cd ios && pod install
```

## Use

Call `installGuidance()` once when your JavaScript starts, and wrap each element marketers may point at in a
`<ClikgateAnchor>` with a stable name:

```tsx
import { ClikgateAnchor, installGuidance } from '@clikgate/react-native-engage-guidance';

installGuidance();

<ClikgateAnchor name="deposit_button">
  <Button title="Deposit" onPress={deposit} />
</ClikgateAnchor>
```

A name is a lower-case letter followed by up to 59 lower-case letters, digits or `_`. `<ClikgateAnchor>` is a plain
`View` and takes a View's props. In Test mode the app tells Clikgate which anchors each screen has, so marketers can
pick them; it never records what is on screen.

`installGuidance()` returns `true` when the add-ons are installed. It returns `false`, never throws, and changes
nothing when the native add-ons aren't in this build or aren't the version of Clikgate Engage.

## Licence

Apache 2.0
