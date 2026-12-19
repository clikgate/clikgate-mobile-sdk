# @clikgate/react-native-engage-blocks

The Question and Reveal blocks of Clikgate in-app messages, for React Native and Expo: an optional add-on to
[`@clikgate/react-native-engage`](https://www.npmjs.com/package/@clikgate/react-native-engage).

- **Question**: up to three questions, one at a time: one choice, several choices, a rating of stars or faces, or a
  short answer.
- **Reveal**: a reward under a cover that opens with a tap, with a code that is copied with a tap.

The blocks are drawn by the native blocks add-ons for Android (`com.clikgate:clikgate-engage-blocks`) and iOS (pod
`ClikgateEngageBlocks`), like every other part of a message. This package brings them into your app and installs
them; it draws nothing itself. Apps without it carry none of the blocks' code and are never sent messages that hold
one.

Integration guide: [docs/react-native-engage.md](https://github.com/clikgate/clikgate-mobile-sdk/blob/main/docs/react-native-engage.md),
section 4, "Questions and rewards".

## Requirements

- `@clikgate/react-native-engage` set up as its guide says, in **the same version** as this package.
- React Native 0.76 or later with the New Architecture. Expo: a development build or `npx expo prebuild`.

## Install

```sh
npm install @clikgate/react-native-engage-blocks@3.0.0
cd ios && pod install
```

Autolinking adds the Android library and the pod `clikgate-react-native-engage-blocks`, which bring the native
blocks add-ons. Expo needs no config plugin entry for it.

## Use

Call `installBlocks()` once when your JavaScript starts, before or after `ClikgateMessages.configure`:

```ts
import { installBlocks } from '@clikgate/react-native-engage-blocks';

installBlocks();
```

From then on the app tells Clikgate it can draw the two blocks each time it asks for its messages, and only then is
it sent messages that hold one. More calls change nothing.

`installBlocks()` returns `true` when the blocks are installed. It returns `false`, never throws, and changes nothing
when the native add-ons aren't in this build (the web, Expo Go, an app not rebuilt since the package was added) or
when they and Clikgate Engage aren't the same version. In a development build it then writes one warning.

What the blocks report, and how answers are kept, is the native add-ons' work, the same on both platforms:
`inapp_question_answered` (one event a question, sent only when the person taps the final Submit),
`inapp_reveal` (once per person and message) and `inapp_code_copied`. Answers are your customers' own words: they
are never logged and are kept only until they are sent.

## Size

This package's own JavaScript and native glue: at most 5 KB in an app. The native blocks add-ons have limits of
their own (Android 50 KB after R8, iOS 135 KB).

## Licence

Apache 2.0.
