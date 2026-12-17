# @clikgate/react-native-engage

Clikgate Engage for React Native and Expo: in-app messages your team creates in Clikgate (banners, cards,
carousels, stories, bottom sheets, dialogs and full-screen messages), drawn natively by your app in its own font and
colours, with your app's own values filled in on the phone.

It is an add-on to [`@clikgate/react-native`](https://www.npmjs.com/package/@clikgate/react-native), which it needs:
a thin layer over the native Clikgate Engage add-ons for Android and iOS. The native add-ons check each message,
store its images, lay it out and draw it with native views. This package starts them, tells them about your app
(its keys, languages, screens, custom actions and the names of its own variables), gives each place on your screens
the room its message needs, and hands your app's values to the native add-on when a message asks for them.

Integration guide: [docs/react-native-engage.md](https://github.com/clikgate/clikgate-mobile-sdk/blob/main/docs/react-native-engage.md).

## Requirements

- React Native 0.76 or later with the **New Architecture**, as `@clikgate/react-native`.
- `@clikgate/react-native` 2.1.8 or later (below 3.0.0), set up as its own guide says.
- Expo: SDK 52 or later, with a development build or `npx expo prebuild`. Expo Go can't load native code, so
  in-app messages stay off there.

## Install

```sh
npm install @clikgate/react-native-engage@^3.0.0
cd ios && pod install
```

Autolinking adds the native code. Nothing in your Android or iOS project has to change: no permission, no
manifest entry, no Info.plist key.

Expo: add the plugin, then build again (`npx expo prebuild` or a development build):

```json
{ "expo": { "plugins": ["@clikgate/react-native-engage"] } }
```

The plugin takes no options and changes no file. It warns at prebuild when your app switches the New Architecture
off, because in-app messages then stay off.

Questions and rewards (the Question and Reveal blocks) are an optional add-on of their own:
[`@clikgate/react-native-engage-blocks`](https://www.npmjs.com/package/@clikgate/react-native-engage-blocks), in
the same version as this package, with one call, `installBlocks()`. Apps without it carry none of the blocks' code
and are never sent messages that hold one.

## Set up in five steps

**1. Start in-app messages** with your organisation's public signing keys, once, after `Clikgate.configure`:

```ts
import { Clikgate } from '@clikgate/react-native';
import { ClikgateMessages } from '@clikgate/react-native-engage';

await Clikgate.configure({ sdkKey: 'cg_sdk_...' });
await ClikgateMessages.configure({
  signingKeys: ['cgpk_live_...', 'cgpk_backup_...', 'cgpk_test_...'],
  languages: ['en-NG', 'pcm', 'yo'],
  language: i18n.language,
  actions: { open_kyc: () => navigation.navigate('Kyc') },
});
```

**2. Let messages show over your app.** Put `<ClikgateOverlayHost />` once in your root component, next to your
navigation (not around it). It has no children and takes no space:

```tsx
<>
  <NavigationContainer>{/* your screens */}</NavigationContainer>
  <ClikgateOverlayHost />
</>
```

No pop-up and no story shows while it isn't mounted: leave it out for inline messages only. Story circles still
show in a place without it, but a tap on one opens nothing, so an app with stories keeps the host mounted.

**3. Add places** where your team can show inline messages. Give each one a name your team will see in the
dashboard:

```tsx
<ClikgatePlace name="home_top" style={{ marginHorizontal: 16, marginBottom: 12 }} />
```

On a screen that can be covered by another while it stays mounted (a stack that keeps its screens), also give the
place its screen, `screen="wallet"`: a view of its message then counts only while your app says it is on that
screen, and the dashboard lists the place under it.

**4. Report screens**, so pop-up messages can show when a screen opens. From your navigation container:

```tsx
<NavigationContainer
  ref={navigation}
  onReady={() => ClikgateMessages.setScreen(navigation.getCurrentRoute()?.name ?? '')}
  onStateChange={() => ClikgateMessages.setScreen(navigation.getCurrentRoute()?.name ?? '')}
>
```

or from inside a screen, with `<ClikgateScreen name="wallet" />`.

**5. Register custom actions** that buttons can run, before `configure` (or pass them to it as above):

```ts
ClikgateMessages.registerAction('open_kyc', () => navigation.navigate('Kyc'));
```

A message whose button names an action your app hasn't registered isn't shown. Any tappable block (an image, a
card, a line of text, the whole message) can run a custom action too, exactly as a button does.

A button can also open a page of your app by its path. It reaches your `Clikgate.onDeepLink` listener, on Android
and on iOS. Pages you register (`paths` in `configure`, or `registerPaths`) are suggested to your team in the
editor and are the list the phone checks: once you register any, a button whose page matches none of them opens
its fallback instead. Register none, and every page goes to your listener.

## Stories

A place can show a row of story circles; a tap on one opens the story over your app. Add a place for them and keep
the overlay host mounted. Nothing else:

```tsx
<ClikgatePlace name="home_stories" style={{ marginBottom: 12 }} />
```

and `<ClikgateOverlayHost />` once in your root component (step 2).

**A story opens only through `<ClikgateOverlayHost />`.** Without it the circles show, but a tap opens nothing. The
place collapses when there is no story to show. Keep it out of the rows of a recycled list, as every place. Story
events, the seen state, the player's gestures and screen readers are the native add-ons': your JavaScript does
nothing for them.

## App variables

Names are shared with Clikgate; values stay on this device and are never sent to Clikgate.

```ts
import { Engage } from '@clikgate/react-native-engage';

Engage.setLocalVariables([
  { name: 'first_name', description: 'Customer first name' },
  { name: 'balance', description: 'Wallet balance, like ₦12,400' },
  { name: 'tier', description: 'Bronze, Silver or Gold' },
]);

Engage.onMessageValues(async (needed) => ({
  first_name: session.user?.firstName,
  balance: formatNaira(await wallet.currentBalance()),
  tier: session.user?.tier,
}));
```

Messages write them `{{first_name}}` or `{{first_name|there}}`. `Engage` is `ClikgateMessages` under a shorter name.

- Call `setLocalVariables` once at start, best before `configure` (the names then go with the start); a later call
  replaces the list. Only names and descriptions are sent, by the native add-on, when they change.
- `onMessageValues` is called only when a message that uses a variable is about to be drawn, with only that
  message's names. Return text, within 300 ms. A name left out, a value that isn't text (format a number yourself),
  a throw or a late answer shows the fallback, and the message still shows on time.
- Nobody signed in: return nothing (`{}` or `undefined`). There is nothing to clear on sign-out.
- Values aren't stored, logged or sent. Pictures for the dashboard from a paired phone cover them, unless the phone
  was paired with "Pair and show my values".
- Give the function at every start of your JavaScript: it is JavaScript state, gone after a reload in development
  until your startup code runs again.
- Keep it fast and free of side effects: it can be called again before an earlier call has answered, and after 8
  calls without an answer it is left alone until one answers.

The guide's "App variables" section has the details.

## Signing keys

Every message is signed on your organisation's own server, with your organisation's secret key, before it can
reach a phone. The app is given the matching **public** keys (`cgpk_live_...`, `cgpk_backup_...`,
`cgpk_test_...`) and shows a message only when one of them signed it. Public keys aren't secret: they can only
check a signature, never make one.

A secret key (`cgsk_...`) must never be put in an app. If one is passed to `configure` it is left out, and the
log says so without showing it.

The keys of the first `configure` that brings any hold for as long as the app runs: no later call can change
them. New keys reach your users with a new version of your app.

## Languages

Pass your app's languages to `configure`, and tell the package when the language changes. With i18next:

```ts
i18n.on('languageChanged', (code) => ClikgateMessages.setLanguage(code));
```

A message on screen is drawn again in the new language at once, or closes when it has no version in that language
and no fallback.

## Your brand

Give a theme: messages your team sets to "Match my app" use its colours, corner radius and appearance, and every
message uses its font:

```ts
await ClikgateMessages.configure({
  signingKeys: [/* ... */],
  theme: {
    colors: { primary: '#0B5FFF', surface: '#FFFFFF', text: '#111111' },
    darkColors: { primary: '#5C9DFF', surface: '#121212', text: '#F2F2F2' },
    cornerRadius: 12,
    appearance: 'system',
    fontFamily: 'Inter',
    fontWeights: [400, 600, 700],
  },
});
ClikgateMessages.setTheme(nextTheme); // later, for example when the person picks another theme
```

Colours are `#RGB`, `#RRGGBB` or `#RRGGBBAA`. A value that isn't usable is left out; the rest still apply.

On Android the font's files are found in your app's `assets/fonts` by the family's name and a weight
(`Inter-Regular.ttf`, `Inter-Bold.ttf`), or in `res/font` (`inter.ttf`, `inter.xml`). When your files are named
otherwise, name them by weight: `fontFiles: { 400: 'Brand-Text', 700: 'Brand-Heavy' }`. The guide's "Your brand"
section has the rules.

## Updates without an app restart

The phone asks Clikgate whether anything changed: when the app opens, when it returns to the foreground, when the
network comes back, and every `checkIntervalSeconds` while the app is in the foreground. New messages, edits and
pauses reach phones within about 4 minutes while the app is open (with the default), and at once when it is next
opened. A message on screen in a place is updated where it is; an open pop-up is never changed under the person,
and the new version shows from the next display.

```ts
await ClikgateMessages.configure({
  signingKeys: [/* ... */],
  checkIntervalSeconds: 120, // default 180; allowed 60 to 900
});
```

- **Default 180 seconds (3 minutes). Allowed 60 to 900 seconds.** The native add-on clamps a value outside that
  range to the nearest end and writes one line to the debug log (in debug builds). A value that isn't a number is
  left out, with one line in the log, and the default applies.
- "Check my setup" in the dashboard shows each app's interval once a phone has reported it.

Rules that always win over your setting, to save your users' data and battery:

- **Never in the background.** One check when the app returns to the foreground.
- **Skipped when the SDK already talked to Clikgate** within the interval (for example while sending events).
- **Data Saver (Android), Low Data Mode (iOS) or a 2G connection:** every 600 seconds (10 minutes), or your
  setting if it is longer.
- **Clikgate's remote switch** can only make checks less frequent: the longer of it and your setting is used.
- **At most 60 checks per phone per hour,** whatever happens.
- **Small:** a "nothing changed" answer is at most 0.5 KB; a typical user spends about 2 to 10 KB per hour of app
  use on it. Messages are fetched only when something changed, after a random wait of 0 to 30 seconds, so many
  phones don't fetch at the same moment.
- **When a check fails** (no network, Clikgate can't be reached), nobody sees anything, stored messages keep
  working, and the phone tries again after 1, 2, 4 and 8 minutes, then every 15 minutes, back to normal after the
  next success. While Clikgate can't be reached a pause can't reach the phone: the message keeps showing until
  then, or until its end date.

## Previews on your phone

To see a message on your own phone ("Preview on my phone" in the dashboard), scan the dashboard's QR code with the
phone's camera. It is one of your Clikgate links: it opens your app, and the phone asks the person holding it
before it pairs. There is nothing to write for it. Where that isn't possible, pair with the code the dashboard
shows:

```ts
const paired = await ClikgateMessages.pair(code); // true or false; it never rejects
ClikgateMessages.unpair(); // ends this phone's time as a preview phone
```

## The off switch

```ts
ClikgateMessages.setEnabled(false);
```

Any message on screen goes at once, and in-app messages stop completely (no calls, no downloads, no drawing) until
you pass `true`. It holds for this run of the app: call it at each start for as long as messages should stay off.
Deep links, attribution, goals and referrals are never affected.

## Status

`ClikgateMessages.status()` returns `{ on, reason }`. While messages are off, `reason` says why:

| Reason | Meaning |
|---|---|
| `unsupported_platform` | Not Android or iOS (for example the web). |
| `old_architecture` | The app runs React Native's old architecture. |
| `not_linked` | The native code of this package isn't in the build (Expo Go, or not rebuilt after install). |
| `sdk_missing` | `@clikgate/react-native` couldn't be loaded. A bare React Native app doesn't build without it, so this is seen in tests, and in apps whose bundler lets a missing package through. |
| `sdk_too_old` | `@clikgate/react-native` is older than 2.1.8. |
| `sdk_too_new` | `@clikgate/react-native` is 3.0.0 or later. |
| `native_mismatch` | The native code in the app can't work with this JavaScript: rebuild the app. |
| `not_configured` | `ClikgateMessages.configure` hasn't been called, or hasn't answered yet. |
| `no_signing_keys` | `configure` was given no public signing key. |
| `native_refused` | The native add-on didn't start. |
| `disabled` | The app called `setEnabled(false)`. |
| `circuit_open` | Three failures in ten minutes; off, in the native add-on too, until the app starts again. |

When a check of the build or of `configure` fails, the log also gets one line (once) that says what is wrong;
on the web, none. Lines start with `[Clikgate Engage]`.

## Places and your layout

- An empty place takes no room. Its height is the message's own; `height`, `flex`, `minHeight`, `maxHeight` and
  `aspectRatio` in its style don't apply.
- Margins above and below a place apply only while a message shows, so an empty place leaves nothing behind.
  Padding and borders above and below aren't used.
- In a parent that spaces its children with `gap`, an empty place still counts as a child. Give the place margins
  instead.
- Keep places out of the rows of a recycled list (`FlatList`, `SectionList` and similar). A list's header is fine.
- On tablets a message is at most 600 points wide (dp on Android), centred in the place: give the place the full
  width.

## API

| Name | What it is |
|---|---|
| `ClikgateMessages` (also `Engage`) | `configure`, `setLanguage`, `setScreen`, `setTheme`, `setEnabled`, `isEnabled`, `registerAction`, `registerPaths`, `setLocalVariables`, `onMessageValues`, `pair`, `unpair`, `checkSetup`, `clearCache`, `setDebugLogEnabled`, `status`, `version` |
| `<ClikgatePlace name screen? />` | A place for inline messages and story circles (`ClikgatePlaceProps`). |
| `<ClikgateOverlayHost />` | Lets pop-ups and stories show over your app. |
| `<ClikgateScreen name />` | Reports a screen from inside it (`ClikgateScreenProps`). |
| `ClikgateMessagesConfig` | The options of `configure`. |
| `ClikgateMessageTheme`, `ClikgateMessageColors` | Your theme. |
| `ClikgateActionHandler` | A custom action's handler. |
| `ClikgateLocalVariable` | One of your app's variables: `{ name, description? }`. |
| `ClikgateMessageValues` | Your function for `onMessageValues`: `(needed) => answer`, plain or `async`. |
| `ClikgateMessageValuesAnswer` | What it answers: text by name, or nothing. |
| `ClikgateMessagesStatus`, `ClikgateMessagesOffReason`, `ClikgateSetupStep` | What `status()` and `checkSetup()` answer. |
| `VERSION` | This package's version. |

## How it is built to be safe

- Nothing runs until you call `configure`: importing the package and mounting its components load no native code.
- Your app's JavaScript can start and stop in-app messages, describe your app and give a place room. No call
  takes a message, a layout or an address to draw. The native add-on checks each message's signature against your
  public keys before it shows it.
- Every call checks what it is given and catches what goes wrong inside it: none throws, and no promise rejects.
  A call that can't be honoured does nothing, and `status()` says why.
- The components are leaves: they never wrap your own components. Each sits inside its own error boundary, so a
  failure in a place leaves nothing in its position and the rest of your screen as it was.
- After three failures of its own in ten minutes, the package switches in-app messages off until the app starts
  again, in the native add-on too. An error in your own action handler counts as a failed tap, not against the
  package.
- The signing keys of the first `configure` can't be changed by a later call from any code in the app.
- A place opens only when its message is ready, with every image already on the phone.

## Licence

Apache 2.0. See [LICENSE](LICENSE).
