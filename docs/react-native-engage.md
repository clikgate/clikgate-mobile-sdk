# Clikgate Engage for React Native — in-app messages

`@clikgate/react-native-engage` shows the in-app messages your team creates in Clikgate: inline banners, cards and
carousels in named places on your screens, and bottom sheets, dialogs and full-screen messages over your app. Each
message is drawn natively, in your app's own font and colours.

It is an add-on to `@clikgate/react-native` (the Clikgate SDK for React Native, see [react-native.md](react-native.md)),
which it needs. It is a thin layer over the native Clikgate Engage add-ons for Android and iOS:

- the **native add-ons** fetch your organisation's messages, check each one's signature, store its images, lay it
  out and draw it with native views;
- **this package** starts them, tells them about your app (its public signing keys, languages, screens, custom
  actions and pages, theme), and gives each place on your screens the room its message needs.

Your app's JavaScript can't show, build or change a message. It can start and stop in-app messages, describe your
app and give a place room.

Requirements:

- React Native 0.76 or later with the **New Architecture** (as `@clikgate/react-native`).
- `@clikgate/react-native` 2.1.8 or later, below 3.0.0, set up as its guide says.
- Expo: SDK 52 or later with a development build or `npx expo prebuild`. Not Expo Go (section 13).

## 1. Install

```sh
npm install @clikgate/react-native-engage@^3.0.0
cd ios && pod install
```

Autolinking adds the Android library and the pod `clikgate-react-native-engage`, which bring the native Clikgate
Engage add-ons. Nothing in your Android or iOS project has to change: the add-on needs no permission, no manifest
entry and no Info.plist key.

**Expo**: add the config plugin to `app.json` (or `app.config.*`), then make a new development build or run
`npx expo prebuild`:

```json
{ "expo": { "plugins": ["@clikgate/react-native-engage"] } }
```

Keep the Clikgate SDK's own plugin entry as it is; this one goes next to it.

The plugin takes no options and changes no native file. It warns at prebuild when the app switches the New
Architecture off (for the app, or for Android or iOS alone), because in-app messages then stay off there.

## 2. Configure

Call `ClikgateMessages.configure` once when your app starts, after `Clikgate.configure`:

```ts
import { Clikgate } from '@clikgate/react-native';
import { ClikgateMessages } from '@clikgate/react-native-engage';

await Clikgate.configure({ sdkKey: 'cg_sdk_...', linkDomains: ['inv.myapp.com'] });
await ClikgateMessages.configure({
  signingKeys: ['cgpk_live_...', 'cgpk_backup_...', 'cgpk_test_...'],
  languages: ['en-NG', 'pcm', 'yo', 'ha', 'ig'],
  language: i18n.language,
  actions: { open_kyc: () => navigation.navigate('Kyc') },
  paths: ['/wallet/fund', '/product/:id'],
  theme: { colors: { primary: '#0B5FFF' }, cornerRadius: 12 },
});
```

| Option | What it is |
|---|---|
| `signingKeys` | Your organisation's public signing keys, as text. Required. |
| `languages` | Your app's languages, as BCP-47 codes (`en-NG`, `pcm`, `yo`, `ha`, `ig`, `fr`). |
| `language` | The language your app is in now. |
| `actions` | Custom actions buttons can run, by key (section 6). |
| `paths` | Pages your app opens by path, suggested to your team in the editor (section 6). |
| `theme` | Your colours, corner radius and font (section 8). |

`configure` resolves `true` when in-app messages may run in this build, and `false` when they can't
(`status()` says why). It never rejects.

Until your organisation publishes its first message, the native add-on then does nothing at all: no network call,
no download, no drawing.

### Signing keys

Every message is signed on your organisation's own server, with your organisation's secret key, before it can
reach a phone. The app holds the matching **public** keys and shows a message only when one of them signed it. A
message changed on the way, or made by anyone without your secret key, isn't shown.

- Public keys start with `cgpk_live_`, `cgpk_backup_` or `cgpk_test_`. Pass all the ones your signing setup gave
  you. They aren't secret: they can only check a signature, never make one.
- A secret key (`cgsk_...`) must never be put in an app. If one is passed to `configure`, it is left out and the log
  says so without showing it.
- Without a public key in-app messages stay off (`no_signing_keys`).

## 3. The overlay host

`<ClikgateOverlayHost />` lets messages show over your app: bottom sheets, dialogs, full-screen messages, and the
preview of any message on a paired phone. Put it once in your root component, **next to** your navigation, not
around it:

```tsx
import { ClikgateOverlayHost } from '@clikgate/react-native-engage';

export function App() {
  return (
    <>
      <NavigationContainer>{/* your screens */}</NavigationContainer>
      <ClikgateOverlayHost />
    </>
  );
}
```

It has no children, takes no space and no touches, and draws nothing itself. When it mounts, the native add-on
learns that your own screens are up and messages may show over them. It draws each message above your app with
native views and takes it away again; nothing of your app is changed. A React Native `Modal` stays above messages.

## 4. Places

A place is a named spot in one of your screens where your team can show an inline message:

```tsx
import { ClikgatePlace } from '@clikgate/react-native-engage';

<ScrollView>
  <Header />
  <ClikgatePlace name="home_top" style={{ marginHorizontal: 16, marginBottom: 12 }} />
  <Balance />
</ScrollView>
```

- **Name.** Lowercase letters, digits and `_`, starting with a letter, at most 60 characters (`home_top`,
  `wallet_after_balance`). Your team picks the place by this name in the dashboard. Anything else shows nothing.
- **Screen.** A place belongs to the screen last given to `setScreen` when it appeared. Pass `screen="wallet"` to
  name it yourself.
- **Empty means nothing.** While there is no message for this person the place takes no height, and its margins
  above and below take none either. When a message is ready (its content and every image already on the phone) the
  place opens to the message's height in one short move, or at once when the phone has animations off.

### Style rules

- Give the place the width the message should have, and its side margins. Leave its height to the message:
  `height`, `flex`, `minHeight`, `maxHeight` and `aspectRatio` in its style don't apply.
- Margins above and below apply only while a message shows. Padding and borders above and below aren't used.
- In a parent that spaces its children with `gap`, an empty place still counts as a child, so the gap shows twice
  around it. Give the place margins instead of using `gap` there.
- Keep places out of the rows of a recycled list (`FlatList`, `SectionList` and similar): a recycled row would show
  the place again and again. A list's header or footer is fine.
- A new `name` is a new place, natively too.

## 5. Screens

Tell the package which screen the person is on, by the name your team sees in the dashboard. Pop-up messages can
show when a screen opens or after some seconds on it, and places are listed by screen.

Pop-ups never show on quiet screens: by default any screen whose name has `login`, `pin`, `otp`, `password` or
`payment` in it.

### With React Navigation

Report the current route from your navigation container. This covers every screen, including ones you come back
to:

```tsx
import {
  NavigationContainer,
  useNavigationContainerRef,
} from '@react-navigation/native';
import { ClikgateMessages } from '@clikgate/react-native-engage';

export function App() {
  const navigation = useNavigationContainerRef();
  const report = () => {
    const name = navigation.getCurrentRoute()?.name;
    if (name) ClikgateMessages.setScreen(name);
  };
  return (
    <>
      <NavigationContainer ref={navigation} onReady={report} onStateChange={report}>
        {/* your navigators */}
      </NavigationContainer>
      <ClikgateOverlayHost />
    </>
  );
}
```

If your route names aren't the names your team should see, map them first (for example
`{ WalletHome: 'wallet' }[name] ?? name`).

### From inside a screen

`<ClikgateScreen name="…" />` calls `ClikgateMessages.setScreen(name)` when it mounts and whenever `name` changes.
It renders nothing and changes nothing around it:

```tsx
import { ClikgateScreen } from '@clikgate/react-native-engage';

function WalletScreen() {
  return (
    <>
      <ClikgateScreen name="wallet" />
      {/* the screen */}
    </>
  );
}
```

A screen you come back to without it mounting again (the screen under another one in a stack, a tab) isn't
reported again. With React Navigation, mount it only while the screen is in front:

```tsx
import { useIsFocused } from '@react-navigation/native';

function WalletScreen() {
  const focused = useIsFocused();
  return (
    <>
      {focused ? <ClikgateScreen name="wallet" /> : null}
      {/* the screen */}
    </>
  );
}
```

Other navigation libraries: call `ClikgateMessages.setScreen(name)` wherever your app learns that the screen
changed.

## 6. Custom actions and app pages

**Custom actions** are buttons that run your own code (for example `open_kyc`). Your team picks the action in the
editor; your handler runs just after the tap, with the values the message gives, as text:

```ts
ClikgateMessages.registerAction('open_kyc', (values) => {
  navigation.navigate('Kyc', { step: values.step });
});
```

- Keys are lowercase letters, digits and `_`, starting with a letter, at most 60 characters.
- **Register your actions before `configure`, or pass them to it** as `actions`. A message whose button names an
  action the app hasn't registered isn't shown. An action registered later is known at once, but a message already
  read without it stays hidden until the messages are read again.
- A handler given again for the same key takes the place of the earlier one.
- If your handler throws or its promise rejects, the message stays where it is and the tap is reported as failed.
  In a development build you see your own error. It never counts against the package.

**App pages.** A button can open a page of your app by path (for example `/wallet/fund`). It reaches your
`Clikgate.onDeepLink` listener as a link into your app does, so the routing you have for links handles it. To have
your pages suggested to your team in the editor, pass them to `configure` as `paths`, or later:

```ts
ClikgateMessages.registerPaths(['/wallet/fund', '/product/:id']);
```

## 7. Languages

Pass your app's languages and its current language to `configure`, and tell the package when the language changes.
With i18next:

```ts
await ClikgateMessages.configure({
  signingKeys: [/* ... */],
  languages: ['en-NG', 'pcm', 'yo', 'ha', 'ig'],
  language: i18n.language,
});
i18n.on('languageChanged', (code) => ClikgateMessages.setLanguage(code));
```

A message on screen is drawn again in the new language at once, or closes when it has no version in that language
and no fallback.

## 8. Your brand

Messages use your colours, corner radius and font when you give a theme, to `configure` or later to `setTheme`:

```ts
import { type ClikgateMessageTheme } from '@clikgate/react-native-engage';

const theme: ClikgateMessageTheme = {
  colors: { primary: '#0B5FFF', surface: '#FFFFFF', text: '#111111', onPrimary: '#FFFFFF' },
  darkColors: { primary: '#5C9DFF', surface: '#121212', text: '#F2F2F2' },
  cornerRadius: 12,
  appearance: 'system',
  fontFamily: 'Inter',
  fontWeights: [400, 600, 700],
};

await ClikgateMessages.configure({ signingKeys: [/* ... */], theme });
ClikgateMessages.setTheme(theme); // when it changes, for example when the person picks another theme
```

| Field | Values |
|---|---|
| `colors`, `darkColors` | `primary`, `secondary`, `surface`, `text`, `accent`, `onPrimary`, `muted`, each `#RGB`, `#RRGGBB` or `#RRGGBBAA` (the last two digits are the opacity), any letter case. `darkColors` apply in dark appearance. |
| `cornerRadius` | Layout units for cards, sheets and buttons. Values below 0 or above 64 are taken as 0 or 64. |
| `appearance` | `light`, `dark`, or `system` to follow the phone's setting. |
| `fontFamily` | Your font, by the name you load it with: on Android the name of its file in `res/font` (for example `inter`), on iOS its family name (for example `Inter`). With Expo, a font your build includes. |
| `fontWeights` | The weights of that font your app has: multiples of 100 from 100 to 900. |

Everything is optional; what you leave out comes from the dashboard. A value that isn't one of the above is left
out, and the rest still apply. A font the phone can't find falls back to the phone's own font.

## 9. Previews and pairing

To see a message on your own phone ("Preview on my phone" in the dashboard), pair the phone. Pass the code the
dashboard shows, or the whole text of its QR code if your app can scan one:

```ts
const paired = await ClikgateMessages.pair(code);
```

It resolves `true` when the phone was paired, and never rejects. Pairing works in test builds and in the app from
the store: what a paired phone may show is decided by the native add-on from each message's signature, and a
preview shows only on the phone that was paired, for a limited time. Previews of every format need the overlay host
(section 3).

A simple way in: a hidden field in your app's debug or settings menu where you type the code.

## 10. Check my setup

```ts
const steps = await ClikgateMessages.checkSetup(); // [{ name, passed }]
```

Each step has a name and whether it passed. The first steps are this package's own, in the order it checks them
when you call `configure`:

| Step | Passes when |
|---|---|
| `react_native_platform` | The app runs on Android or iOS. |
| `new_architecture` | The app runs React Native's New Architecture. |
| `engage_native_code` | The native code of this package is in the build. |
| `clikgate_sdk` | `@clikgate/react-native` is installed, 2.1.8 or later and below 3.0.0. |
| `engage_bridge` | The native code in the build and this JavaScript are from the same release. |
| `signing_keys` | `configure` was given a public signing key. |
| `engage_started` | `configure` was called and the native add-on started. |
| `enabled` | The app hasn't switched in-app messages off. |
| `healthy` | The package hasn't switched its JavaScript side off after repeated failures. |

Only what is known is listed: while in-app messages are off, the list ends with the step that failed, and steps
that weren't checked yet are left out. Before `configure` only `engage_started` is listed, as failed.

While in-app messages run, the native add-on's steps follow: the theme, the places, the screens, every button's page
and custom action in the messages this phone has, the languages and the font. With a test SDK key the result also
appears in the dashboard.

## 11. The off switch

```ts
ClikgateMessages.setEnabled(false);
```

- Any message on screen goes at once, every place closes, and in-app messages stop completely (no calls, no
  downloads, no drawing) until you pass `true`.
- It holds for this run of the app. Call it at each start for as long as messages should stay off; take the call
  out and messages come back.
- Deep links, attribution, goals and referrals are never affected.
- `ClikgateMessages.isEnabled()` is `false` after `setEnabled(false)`.

In-app messages can also be stopped from Clikgate's side, and the native add-ons stop by themselves when something
is wrong on the phone. A place then simply closes.

## 12. Status

```ts
const { on, reason } = ClikgateMessages.status();
```

`on` is `true` while in-app messages run. While they are off, `reason` is one of:

| Reason | Meaning |
|---|---|
| `unsupported_platform` | Not Android or iOS (for example the web). |
| `old_architecture` | The app runs React Native's old architecture. |
| `not_linked` | The native code of this package isn't in the build. |
| `sdk_missing` | `@clikgate/react-native` isn't installed. |
| `sdk_too_old` | `@clikgate/react-native` is older than 2.1.8. |
| `sdk_too_new` | `@clikgate/react-native` is 3.0.0 or later. |
| `native_mismatch` | The native code in the app was built from another release of this package. |
| `not_configured` | `configure` hasn't been called, or hasn't answered yet. |
| `no_signing_keys` | `configure` was given no public signing key. |
| `native_refused` | The native add-on didn't start. |
| `disabled` | The app called `setEnabled(false)`. |
| `circuit_open` | Three failures in ten minutes; off until the app starts again. |

The build is looked at once, the first time you call `configure`, in the order of the table, and the first check
that fails is the reason. When a check of the build or of `configure` fails, the log gets one line (once) that says
what is wrong. Lines start with `[Clikgate Engage]` and are written with `console.warn`,
so they are in the device log of a release build too.

## 13. Old architecture, Expo Go and the web

On these, in-app messages stay off and nothing else changes:

- **Old architecture.** `status().reason` is `old_architecture` and the log has one line. Your app runs as before.
- **Expo Go.** Expo Go can't load this package's native code: `status().reason` is `not_linked`, with one line in
  the log. Use a development build to see messages.
- **Web.** `status().reason` is `unsupported_platform`, with no line, so code shared with the web needs no check.

In each case every call still works and does nothing, `configure` resolves `false`, and the components render
nothing. You don't need to wrap them in a check of your own.

A JavaScript update delivered over the air to an app built with an older release of this package is the same
case: `native_mismatch`, one line, messages off until the app is built again.

## 14. The Expo config plugin

```json
{ "expo": { "plugins": ["@clikgate/react-native-engage"] } }
```

- It takes no options: signing keys, languages and actions are given to `configure`, in one place.
- It changes no native file. Autolinking is all the native project needs.
- It warns at prebuild when the app sets `newArchEnabled: false`, for the app or for one platform.

## 15. How it is built to be safe

- **Nothing runs until you ask.** Importing the package and mounting its components load no native module. Nothing
  is looked at until you call `configure`. On the phone the package keeps no file, no stored value and no thread of
  its own.
- **Your JavaScript can't put a message on screen.** No call takes a message, a layout, an ID or an address to draw.
  Messages come only from the native add-on, which shows one only when your organisation's key signed it. A bug or a
  bad dependency in your app's JavaScript can switch messages off, not show one.
- **Every call is checked.** Each call checks what it is given and catches what goes wrong inside it: none throws,
  and no promise rejects, whatever the argument, the platform or the state. A call that can't be honoured does
  nothing, and `status()` says why.
- **Your tree stays yours.** The components are leaves: they never wrap your own components, so their error
  boundary can't hide an error of yours. A failure in or under a place leaves nothing in its position and the rest
  of the screen as it was without it.
- **A breaker.** After three failures of its own in ten minutes, the package switches its JavaScript side off until
  the app starts again (`circuit_open`). An error in your own action handler is a failed tap, not a failure of the
  package.
- **Drawing is native.** Signatures, images, layout, time limits and drawing are the native add-ons', with their
  own checks. Message code runs outside React Native's own layout pass, and a place opens only when its message is
  ready.
- **Versions are checked at run time.** The package checks the Clikgate SDK's version and that its native code and
  JavaScript are from the same release, and stays off with one line when they don't fit.

## 16. Troubleshooting

Start with `ClikgateMessages.status().reason`:

| Reason | What to do |
|---|---|
| `unsupported_platform` | Nothing: messages run on Android and iOS only. |
| `old_architecture` | Switch the New Architecture on (`newArchEnabled=true` in `android/gradle.properties`, `RCT_NEW_ARCH_ENABLED=1` for `pod install`, or remove `newArchEnabled: false` from your Expo config), then rebuild. |
| `not_linked` | Rebuild the app after installing (`cd ios && pod install` first). Expo: use a development build or `npx expo prebuild`, not Expo Go. |
| `sdk_missing` | Install `@clikgate/react-native` and set it up, then rebuild. |
| `sdk_too_old` | Update `@clikgate/react-native` to 2.1.8 or later, then rebuild. |
| `sdk_too_new` | Update `@clikgate/react-native-engage` to a release that supports your Clikgate SDK. |
| `native_mismatch` | Build the app again, so its native code and JavaScript come from the same release of this package. An over-the-air update can't change native code. |
| `not_configured` | Call `ClikgateMessages.configure` at start, after `Clikgate.configure`, and wait for it. |
| `no_signing_keys` | Pass your organisation's public keys (`cgpk_...`) as `signingKeys`. A secret key (`cgsk_...`) is left out. |
| `native_refused` | Read the native add-on's own line in the device log (Android Logcat, the Xcode console). |
| `disabled` | Your app called `setEnabled(false)`. Call `setEnabled(true)`, or take the call out. |
| `circuit_open` | Read the log lines just before it: each names the step that failed. Messages come back at the next start. |

Messages are on but one doesn't show:

| What you see | What to check |
|---|---|
| No inline message | The place's `name` is exactly the one your team picked, and the place is on screen. |
| No pop-up | `<ClikgateOverlayHost />` is mounted, and the screen is reported (section 5) with the name your team picked. Quiet screens never get pop-ups. |
| A message with a button never shows | Its custom action is registered before `configure` (section 6). |
| Wrong language | `setLanguage` is called when your app's language changes (section 7). |
| An empty gap around a place | The parent uses `gap`: give the place margins instead (section 4). |

`ClikgateMessages.setDebugLogEnabled(true)` explains in the device log why each message did or didn't show, with
internal IDs only. The native add-ons keep it to test builds. `ClikgateMessages.clearCache()` deletes the stored
messages and images and fetches them again, to try the first download.

## 17. Example app

`react-native-engage/example` (bare React Native 0.86.3): a home screen and a wallet screen with three places
(`home_top`, `home_bottom`, `wallet_banner`), the overlay host, a custom action (`open_wallet`), the language and
off switches, pairing with a code from the dashboard and "Check my setup". Both packages are linked from this
repository (`example/react-native.config.js`), and Metro resolves them from their sources
(`example/metro.config.js`).

```sh
cd react-native-engage && npm ci --ignore-scripts && cd example && npm ci
CLIKGATE_SDK_KEY=cg_sdk_... CLIKGATE_SIGNING_KEYS=cgpk_test_...,cgpk_live_... \
CLIKGATE_API_BASE_URL=http://10.0.2.2:8000 \
npx react-native start --reset-cache

# Android (publishes the native SDK and the Clikgate Engage add-on to ~/.m2 first)
(cd ../../android && ./gradlew :clikgate:publishToMavenLocal :clikgate-messages:publishToMavenLocal)
cd android && ./gradlew installDebug

# iOS (the Clikgate and ClikgateEngage pods come from ../../../ios)
npm run pods && npx react-native run-ios
```

Without `CLIKGATE_SIGNING_KEYS` in-app messages stay off, and the home screen says `no_signing_keys`.

## 18. Development

```sh
cd react-native-engage
npm ci --ignore-scripts   # the Clikgate SDK is linked from ../react-native; its own build isn't needed here
npm test                  # Jest: the API, the guard, places, the overlay host, the bridge as text, the Expo plugin
npm run typecheck
npm run lint
npm run check:size        # JavaScript size (minified, and as Hermes bytecode) and what importing the package costs
npm run build             # lib/ (bob) + plugin/build
```

The package's own size in an app may be at most 150 KB: its JavaScript plus its native glue (the native add-ons
have budgets of their own). The glue is measured from the example app's builds:

```sh
# Android: after ./gradlew assembleDebug -PreactNativeArchitectures=arm64-v8a in example/android
scripts/measure_glue_android.py
# iOS: after a Release build for a device with the linker's map (the command is at the top of the script)
scripts/measure_glue_ios.py example/ios/build/linkmap.txt
# Then, with the numbers they print:
node scripts/check_size.mjs --android-classes <bytes> --android-native <bytes> --ios-native <bytes>
```

After an intended change of the public API: `UPDATE_API_SNAPSHOT=1 npx jest publicApi`. After a change of the
native code or the specs, `scripts/check_ios_glue.sh` type-checks the Swift without a build, and
`npm run clean` removes build output an older build left behind (autolinking reads the package's `lib/` too).
