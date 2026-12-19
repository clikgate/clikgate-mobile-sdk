# Clikgate Engage for React Native — in-app messages

`@clikgate/react-native-engage` shows the in-app messages your team creates in Clikgate: inline banners, cards,
carousels and rows of story circles in named places on your screens, and bottom sheets, dialogs, full-screen messages
and stories over your app. Each message is drawn natively, in your app's own font and colours, and can greet the
person with values your app fills in on the phone (section 7).

It is an add-on to `@clikgate/react-native` (the Clikgate SDK for React Native, see [react-native.md](react-native.md)),
which it needs. It is a thin layer over the native Clikgate Engage add-ons for Android and iOS:

- the **native add-ons** fetch your organisation's messages, check each one's signature, store its images, lay it
  out and draw it with native views;
- **this package** starts them, tells them about your app (its public signing keys, languages, screens, custom
  actions and pages, theme, the names of its own variables), gives each place on your screens the room its message
  needs, and passes your app's values to the native add-on when a message asks for them.

Your app's JavaScript can't show, build or change a message. It can start and stop in-app messages, describe your
app and give a place room.

Requirements:

- React Native 0.76 or later with the **New Architecture** (as `@clikgate/react-native`).
- `@clikgate/react-native` 2.2.0 or later, below 3.0.0, set up as its guide says.
- Expo: SDK 52 or later with a development build or `npx expo prebuild`. Not Expo Go (section 14).

## 1. Install

```sh
npm install @clikgate/react-native-engage@^3.0.0
cd ios && pod install
```

Autolinking adds the Android library and the pod `clikgate-react-native-engage`, which bring the native Clikgate
Engage add-ons (on iOS the pod carries the add-on itself: CocoaPods fetches nothing else for it). Nothing in your Android or iOS project has to change: the add-on needs no permission, no manifest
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
| `paths` | Pages your app opens by path: suggested to your team in the editor, and the list the phone checks (section 6). |
| `theme` | Your colours, corner radius and font (section 9). |
| `checkIntervalSeconds` | How often, in seconds, the phone checks for changes while the app is in the foreground. Default 180, allowed 60 to 900 (below). |

The options are typed as `ClikgateMessagesConfig`. `configure` resolves `true` when in-app messages may run in
this build, and `false` when they can't (`status()` says why). It never rejects.

Until your organisation publishes its first message, the native add-on then does nothing at all: no network call,
no download, no drawing.

### Signing keys

Every message is signed on your organisation's own server, with your organisation's secret key, before it can
reach a phone. The app holds the matching **public** keys and shows a message only when one of them signed it. A
message changed on the way, or made by anyone without your secret key, isn't shown.

- Public keys start with `cgpk_live_`, `cgpk_backup_` or `cgpk_test_`. Pass all the ones your signing setup gave
  you. They aren't secret: they can only check a signature, never make one.
- A secret key (`cgsk_...`) must never be put in an app. If one is passed to `configure`, it is left out and the log
  says so without showing it. So is any other text that doesn't have the form of a public key.
- Without a public key in-app messages stay off (`no_signing_keys`).
- **The first keys hold for as long as the app runs.** The keys of the first `configure` that brings any can't be
  changed by a later call, from your code or anyone else's: a later call with other keys, or with none, runs with
  the first ones, and the log says so once. New keys reach your users with a new version of your app.

### Updates without an app restart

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

## 3. The overlay host

`<ClikgateOverlayHost />` lets messages show over your app: bottom sheets, dialogs, full-screen messages, **stories**,
and the preview of any message on a paired phone. Put it once in your root component, **next to** your navigation, not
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

It has no children, takes no space and no touches, and draws nothing itself. While it is mounted, the native
add-on knows that your own screens are up and messages may show over them. It draws each message above your app
with native views and takes it away again; nothing of your app is changed. On Android a React Native `Modal` is a
window of its own and stays above messages. On iOS messages show in a window above your app's, so above a `Modal`
too.

**No pop-up and no story shows without it.** Leave the host out and your app gets inline messages in places only.
Mount it only where pop-ups are welcome (after sign-in, outside a checkout) and they stay away everywhere else: when
the host is taken out, a pop-up or a story that is up leaves, and none comes until the host is back.

**Stories need it too.** Story circles show in a place whether the host is mounted or not, but a tap on a circle
opens its story over your app through the host: while the host isn't mounted, a tap on a circle opens nothing.
An app with a place for stories keeps the host mounted wherever that place can be seen.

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
- **Screen.** Pass `screen="wallet"`, with the name your app gives `setScreen`, when the screen can be covered by
  another while it stays mounted (a stack that keeps its screens, an overlay, a sheet). A view of the place's
  message is then counted only while your app says it is on that screen (section 5), because nobody sees a place
  under another screen, and the dashboard lists the place under that screen. Report the screen again when the
  person comes back to it. Without `screen` the place counts wherever it is mounted, and the dashboard lists it
  under the screen your app was on when the place first appeared.
- **Empty means nothing.** While there is no message for this person the place takes no height, and its margins
  above and below take none either. When a message is ready (its content and every image already on the phone) the
  place opens to the message's height in one short move, or at once when the phone has animations off.
- **Test ID.** `testID` goes on the place's view, for your UI tests. While in-app messages are off the place
  renders nothing, so it isn't there.
- **Tablets and wide windows.** On a wide screen a message is at most 600 points wide (dp on Android), centred in
  the place. Give the place the full width of the screen, with your usual side margins, and leave the centring to
  the message. The place follows the window, not the device: split screen, a foldable opened or closed and turning
  the phone redraw it at the new width.

The props are typed as `ClikgatePlaceProps`.

### Carousels

Your team sets how a carousel looks in the dashboard; the native add-ons draw it, and your app's code doesn't change.

| Setting | Values | Default |
|---|---|---|
| `slide_size` | `full`, `peek` (the next slide shows at the end) or `centered_peek` (the slide in front in the middle, a neighbour showing on each side) | `full` |
| `slide_gap` | 0 to 32: the room between slides | 8 |
| `side_inset` | 16 to 64: the room a neighbour shows in, with `peek` and `centered_peek` | 32, or 24 with `centered_peek` |
| `slide_corner_radius` | 0 to 24: how round the corners of each slide are | 0 |

Sizes are in dp on Android and points on iOS. Give the place the full width of the screen (no side margins) when the
neighbours should reach its edges.

### Stories

A story is a short run of full-screen parts (up to 10) that people tap through. Your team makes it in the dashboard
and the native add-ons draw it. Your app needs two things, and no code beyond them:

1. **A place for the circles**, for example at the top of your home screen:

   ```tsx
   <ClikgatePlace name="home_stories" style={{ marginBottom: 12 }} />
   ```

2. **`<ClikgateOverlayHost />` mounted** (section 3). The circles show in the place without it, but **a story opens
   only through the overlay host**: while it isn't mounted, a tap on a circle opens nothing.

No call, no prop and no event of your own. A place for stories is a place like any other: give it a name your team
will see, `screen` where the screen can be covered, and keep it out of the rows of a recycled list.

In the place, the stories for it show as a row of up to 8 circles with their labels, sliding sideways when they
don't all fit (also inside a vertical `ScrollView`): a ring in your theme's primary colour for a story not seen yet,
a grey one once it was opened. Unseen stories come first, then by priority. Screen readers call each one "Story:
Offers, not seen" (or "seen"). A place shows its circles only once every picture of the story is on the phone and
checked. With no story to show, the place collapses and takes no room, as an empty place does.

Each part shows for its own time (3 to 15 seconds) with a bar per part at the top, your app's name, the story's label
and a close button. Tap the right side for the next part, the left side for the one before, hold to pause, pull down
to close, swipe sideways for the next or previous story; Back on Android closes it. When the phone is set to remove
animations, or a screen reader is on, parts wait to be moved on and next and back buttons show. A story with a
trigger (app open, a screen, a goal, a link that opened the app) opens over the screen by itself instead, and
follows the same limits and quiet screens as other pop-ups. Taking the overlay host out, or `setEnabled(false)`,
closes a story that is up.

A part's button, and any tappable block in it, runs its action as a button does (section 6). The native add-ons
report what happens (one view per story opened, each part's views and taps, where a story was closed, and whether
it was watched to the end); your JavaScript is told nothing and needs to be told nothing.

### Questions and rewards (optional)

Two blocks come in a package of their own, `@clikgate/react-native-engage-blocks`, so apps that don't use them don't
carry them: the **Question** block (up to three questions, one at a time: one choice, several choices, a rating of
stars or faces, or a short answer) and the **Reveal** block (a reward under a cover that opens with a tap, with a
code that is copied with a tap). The native blocks add-ons draw them, like the rest of a message. Add the package
next to this one, always in the same version, and install the blocks once when your JavaScript starts:

```sh
npm install @clikgate/react-native-engage-blocks@3.0.0
cd ios && pod install
```

```ts
import { installBlocks } from '@clikgate/react-native-engage-blocks';

installBlocks(); // before or after ClikgateMessages.configure
```

Autolinking brings the native add-ons (`com.clikgate:clikgate-engage-blocks`, and on iOS the package's own pod, which
carries the blocks add-on);
Expo needs no plugin entry for it, only a new development build. From then on the app tells Clikgate it can draw the
two blocks each time it asks for its messages, and only then is it sent messages that hold one. An app that never
calls `installBlocks()` is never sent one, and nothing else about its messages changes; if a message with a block
reaches it all the same, nothing of that message is shown and Clikgate is told why (`block_not_drawn`).

`installBlocks()` returns `true` once the blocks are installed. It returns `false`, never throws, and changes nothing
where the native add-ons aren't in the build (the web, Expo Go, an app not rebuilt since the package was added) or
aren't the same version as Clikgate Engage; a development build then writes one warning. What the blocks report:
`inapp_question_answered` (one event a question, sent only when the person taps the final Submit; a message closed
before that sends nothing and asks again next time), `inapp_reveal` (once per person and message; a message
revealed before opens revealed) and `inapp_code_copied`. Your JavaScript is told nothing and needs to be told
nothing. Answers are your customers' own words: the native add-ons never log them and keep them only until they are
sent. The package's own JavaScript and native glue take at most 5 KB of an app; the native add-ons are measured by
themselves (Android at most 50 KB after R8, iOS at most 135 KB).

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
It renders nothing and changes nothing around it. Its props (`name` only) are typed as `ClikgateScreenProps`:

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

**Custom actions** are buttons that run your own code (for example `open_kyc`). Any tappable block can run one too
(below). Your team picks the action in the editor; your handler runs just after the tap, with the values the message
gives, as text. Its type is
`ClikgateActionHandler`: `(values: Readonly<Record<string, string>>) => void | Promise<void>`.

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
- The native add-on keeps every action key it was given until the app starts again. After a reload in
  development that registers fewer actions, a message whose button names a dropped action still shows, and a tap
  on that button is reported as failed.
- If your handler throws or its promise rejects, the message stays where it is and the tap is reported as failed.
  In a development build you see your own error. It never counts against the package.

**App pages.** A button can open a page of your app by path (for example `/wallet/fund`). It reaches your
`Clikgate.onDeepLink` listener as a link into your app does, on Android and on iOS, so the routing you have for
links handles it: `link.path` is the page, `link.data` the values the button carries, and `link.matchType` is
`in_app_message`. Your app needs no URL scheme for this. Call `Clikgate.configure` before
`ClikgateMessages.configure`, and add your `Clikgate.onDeepLink` listener when your app starts.

A page tapped before your app has any `onDeepLink` listener isn't lost and isn't opened then: the Clikgate SDK
keeps it, as it keeps every link that arrives before the first listener (the latest ten), and gives it to the
first listener you add. That can be some time after the tap, and the button's fallback doesn't open in between.
Only where the Clikgate SDK itself isn't set up does the page go nowhere; on iOS the log then says so once.

Tell the package which pages your app opens, with `configure` as `paths`, or later:

```ts
ClikgateMessages.registerPaths(['/wallet/fund', '/product/:id']);
```

The paths do two things. They are suggested to your team in the editor. And they are the list the phone checks:
once your app has registered any, a button whose page matches none of them opens its fallback instead of reaching
your listener, because this version of your app doesn't know that page. Register none, and every page goes to
your listener.

**Tappable blocks.** Besides buttons, your team can make an image, an icon, a line of text, a card or box, or the
whole message tappable: up to four tappable things in a message, buttons included, each named for screen readers,
with a tap area of at least 44 points and a press effect. A tap on one runs its action exactly as a button's: a custom
action reaches the handler you registered, a page of your app reaches your `Clikgate.onDeepLink` listener, with the
same checks. A block whose action this phone can't do is shown without it, and the rest of the message still shows.
There is nothing to add to your code.

## 7. App variables

Names are shared with Clikgate; values stay on this device and are never sent to Clikgate.

A message can greet the person by name or show a balance your app knows, written `{{first_name}}` or, with a
fallback for that one use, `{{first_name|there}}`. Your app does two things: it names the variables it can fill,
and it gives their values when a message asks for them.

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

`Engage` is `ClikgateMessages` under a shorter name: `ClikgateMessages.setLocalVariables` is the same call. A
variable is a plain object (`ClikgateLocalVariable`: `name`, and a `description` if you like). The function
(`ClikgateMessageValues`) may be plain or `async`; it gets the names it is asked for and answers an object of text
by name (`ClikgateMessageValuesAnswer`).

**Naming your variables** with `setLocalVariables`:

- Call it once when your app starts, best before `configure`: the names then go with the start. After `configure`
  works too. A later call replaces the list.
- A name is a letter, then up to 39 letters, digits or `_` (`first_name`, `balance`), at most 200 of them. A name of
  another form is left out, with one line in the log. A description (up to 200 characters) is for your team: never
  put a value in it.
- Only the names and descriptions are sent, by the native add-on, with your app version, and again only when they
  change. Your team sees them in Settings › In-app messages › App variables, where it adds a sample value (for the
  dashboard's previews) and a default fallback for each, and "Check my setup" lists them (section 11).

**Giving the values** with `onMessageValues`:

- Your function is called only when a message that uses one of your variables is about to be drawn, with only the
  names that message uses. A message without your variables never calls it. Values are matched by name, so
  adding or reordering variables never puts one where another should be; a name you didn't list is ignored.
- Return a value for each name you have now, **as text**. A number is yours to format (`String(points)`,
  `formatNaira(balance)`): a value that isn't text takes the fallback, and the log says so once.
- **You have 300 ms.** A name left out, a value that isn't text, a function that throws or rejects, or an answer that
  comes later shows the message's fallback, and the message still shows on time. Your function's error is never
  printed (its message could hold a value) and never counts against in-app messages.
- **Nobody signed in:** return nothing (`{}` or `undefined`), and the fallbacks show. There is nothing to clear on
  sign-out.
- **A value is used for that one drawing only.** It isn't stored, logged or sent to Clikgate. It fills words only
  (text, headings, button labels, image descriptions), never a link or an action, as plain text cut to 60
  characters at most (fewer when your Clikgate settings say so) with control characters removed. Pictures your team
  asks for from a paired phone (section 10) always cover the values, in texts and in button labels alike.
- **Give the function at every start of your JavaScript.** It lives in your JavaScript: after a reload in
  development it is gone until your startup code runs again, and messages show their fallbacks until then.
  `onMessageValues(null)` takes it away.
- **Keep it fast and free of side effects.** It can be called again before an earlier call has answered (two
  messages getting ready at once, or a message asked for again), and after 8 calls without an answer it isn't
  called again until one of them answers.

Clikgate's own values (`{{campaign_name}}`, `{{reward_amount}}` and the others) are written the same way and filled
by Clikgate, not by your function.

## 8. Languages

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

## 9. Your brand

Give a theme, to `configure` or later to `setTheme`. Messages your team sets to "Match my app" use its colours,
corner radius and appearance; every message uses its font:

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
| `colors`, `darkColors` | `ClikgateMessageColors`: `primary`, `secondary`, `surface`, `text`, `accent`, `onPrimary`, `muted`, each `#RGB`, `#RRGGBB` or `#RRGGBBAA` (the last two digits are the opacity), any letter case. `darkColors` apply in dark appearance. Your `primary`, `secondary` and `accent` are used there too unless `darkColors` gives them; the other colours keep a neutral dark default. |
| `cornerRadius` | Layout units for cards, sheets and buttons. Values below 0 or above 64 are taken as 0 or 64. |
| `appearance` | `light`, `dark`, or `system` to follow the phone's setting. |
| `fontFamily` | Your font, by its family name (for example `Inter`). iOS finds it among the fonts your app includes. For Android see "Fonts on Android" below. |
| `fontWeights` | iOS: the weights of that font your app has, multiples of 100 from 100 to 900. Android doesn't read it: the weights are the ones the font's files give. |
| `fontFiles` | Android only: your font's files in `assets/fonts`, by weight, each by its file name with or without `.ttf` or `.otf`, for example `{ 400: 'Inter-Regular', 700: 'Inter-Bold' }`. Needed only when the files aren't named after the family and a weight (below). Give `fontFamily` with it: that is the name Clikgate shows for your font. |

Everything is optional. A colour you leave out keeps a neutral default, the one the dashboard's previews use. A
value that isn't one of the above is left out, and the rest still apply. A font the phone can't find falls back to
the phone's own font.

**Fonts on Android.** A React Native app usually keeps its fonts as files in
`android/app/src/main/assets/fonts`. Android looks for your font in this order, and takes the first that gives a
file:

1. the files you name in `fontFiles`, in `assets/fonts`;
2. a font resource named after the family: `Inter` finds `res/font/inter.ttf` or `res/font/inter.xml` (the name
   in lower case, with `_` for anything but letters and digits). A font family file gives one weight for each
   `<font>` entry;
3. the files in `assets/fonts` that are named after the family and a weight: `Inter-Regular.ttf`,
   `Inter-Medium.ttf`, `Inter-SemiBold.otf`, `Inter-Bold.ttf`, and also `Inter_700Bold.ttf` or `Inter-700.ttf`.
   `Inter.ttf` alone is the regular weight.

The weight words are Thin or Hairline (100), ExtraLight or UltraLight (200), Light (300), Regular, Normal or Book
(400), Medium (500), SemiBold or DemiBold (600), Bold (700), ExtraBold or UltraBold (800), Black or Heavy (900).
File names are compared without regard to letter case, spaces, `-` and `_`. Italic files aren't used. When
nothing is found, messages use the phone's own font.

## 10. Previews and pairing

To see a message on your own phone ("Preview on my phone" in the dashboard), pair the phone. Pairing works in
test builds and in the app from the store: what a paired phone may show is decided by the native add-on from each
message's signature, and a preview shows only on the phone that was paired, for a limited time. Previews of every
format need the overlay host (section 3).

### With the QR code: nothing to write

When your organisation has a link domain, the dashboard's QR code is a Clikgate link on it. Scanning it with the
phone's camera opens your app like any of your Clikgate links, and the Clikgate SDK takes it as it takes every
link your app hands it (the iOS and Android setup in [react-native.md](react-native.md); your
`Clikgate.onDeepLink` listener gets it too, with the path `/`). A moment after the app has opened, the phone asks
the person holding it: "Pair this phone to preview drafts?", with your app's name and what pairing does. Only
"Pair" pairs the phone. Nothing is sent before that answer, "Not now" changes nothing, and one scan is asked
about once. It works before your first message is published too, and any other link causes nothing.

Your JavaScript has nothing to do for this beyond starting in-app messages: the phone asks only in an app that
has called `ClikgateMessages.configure` with its signing keys and hasn't switched in-app messages off. Your code
isn't told how the pairing ended: whoever made the QR code confirms the phone in the dashboard. For a person who
opted out of tracking, and where consent is required and not given yet, the Clikgate SDK doesn't name the link
that opened the app: pair with a code there.

### With a code

```ts
const paired = await ClikgateMessages.pair(code);
```

Pass the code the dashboard shows (or the text `clikgate-pair:<code>` that its QR code holds where your
organisation has no link domain). A code works once, for ten minutes. `pair` resolves `true` when the phone was
paired, never rejects, and always answers: `false` when the native add-on doesn't within thirty seconds, and at
once while in-app messages are off, so a code is never spent on a phone that couldn't show a preview.

A phone is paired only by the person holding it. Take the code on a screen of yours where that person types or
scans it (a hidden field in your app's debug or settings menu will do), and have that screen name your app and
say that the phone will show drafts. Don't pair with a code that reached the app any other way, such as a push
or a link that opened it.

### Unpairing

```ts
ClikgateMessages.unpair();
```

It ends the phone's time as a preview phone at once: the phone forgets its pairing, a preview on screen is taken
off, and Clikgate is told, so the dashboard lists the phone no more (the phone is unpaired also when Clikgate
can't be reached). It answers nothing and never throws; before `configure` has answered it does nothing. Offer it
on the same screen that pairs. To preview again, pair the phone again.

## 11. Check my setup

```ts
const steps = await ClikgateMessages.checkSetup(); // [{ name, passed }]
```

The call always answers: when the native add-on doesn't within fifteen seconds, the list has this package's own
steps only. Each step (`ClikgateSetupStep`) has a name and whether it passed. The first steps are this package's
own, in the order it checks them when you call `configure`:

| Step | Passes when |
|---|---|
| `react_native_platform` | The app runs on Android or iOS. |
| `new_architecture` | The app runs React Native's New Architecture. |
| `engage_native_code` | The native code of this package is in the build. |
| `clikgate_sdk` | `@clikgate/react-native` is installed, 2.2.0 or later and below 3.0.0. |
| `engage_bridge` | The native code in the build and this JavaScript can work together. |
| `signing_keys` | `configure` was given a public signing key. |
| `engage_started` | `configure` was called and the native add-on started. |
| `enabled` | The app hasn't switched in-app messages off. |
| `healthy` | The package hasn't switched in-app messages off after repeated failures. |

Only what `status()` proves is listed: while in-app messages are off, the list ends with the step that failed,
and steps whose result it doesn't prove are left out. Before `configure` only `engage_started` is listed, as
failed; after repeated failures, the five checks of the build and then `healthy`, as failed.

While in-app messages run, the native add-on's steps follow: the theme, the places, the screens, every button's page
and custom action in the messages this phone has, the languages and the font. With a test SDK key the result also
appears in the dashboard, with the names of the app variables your app gave `setLocalVariables` (never a value).

## 12. The off switch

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

## 13. Status

```ts
const { on, reason } = ClikgateMessages.status();
```

The answer is typed as `ClikgateMessagesStatus`. `on` is `true` while in-app messages run. While they are off,
`reason` (`ClikgateMessagesOffReason`) is one of:

| Reason | Meaning |
|---|---|
| `unsupported_platform` | Not Android or iOS (for example the web). |
| `old_architecture` | The app runs React Native's old architecture. |
| `not_linked` | The native code of this package isn't in the build. |
| `sdk_missing` | `@clikgate/react-native` couldn't be loaded. A bare React Native app doesn't build without it, so this is seen in tests, and in apps whose bundler lets a missing package through. |
| `sdk_too_old` | `@clikgate/react-native` is older than 2.2.0. |
| `sdk_too_new` | `@clikgate/react-native` is 3.0.0 or later. |
| `native_mismatch` | The native code in the app can't work with this JavaScript: it was built from a release of this package that this JavaScript can't talk to. |
| `not_configured` | `configure` hasn't been called, or hasn't answered yet. |
| `no_signing_keys` | `configure` was given no public signing key. |
| `native_refused` | The native add-on didn't start. |
| `disabled` | The app called `setEnabled(false)`. |
| `circuit_open` | Three failures in ten minutes; off, in the native add-on too, until the app starts again. |

The build is looked at once, the first time you call `configure`, in the order of the first seven rows, and the
first check that fails is the reason. After those, `circuit_open` comes before the other reasons. When a check of
the build or of `configure` fails, the log gets one line (once) that says what is wrong; on the web, none. Lines
start with `[Clikgate Engage]` and are written with `console.warn`, so they are in the device log of a release
build too.

`ClikgateMessages.version` and the exported `VERSION` are this package's version, for example `3.0.0`.

## 14. Old architecture, Expo Go and the web

On these, in-app messages stay off and nothing else changes:

- **Old architecture.** `status().reason` is `old_architecture` and the log has one line. Your app runs as before;
  `setLocalVariables` and `onMessageValues` only remember what they were given, and your function is never called.
- **Expo Go.** Expo Go can't load this package's native code: `status().reason` is `not_linked`, with one line in
  the log. Use a development build to see messages.
- **Web.** `status().reason` is `unsupported_platform`, with no line, so code shared with the web needs no check.

In each case every call still works and does nothing, `configure` resolves `false`, and the components render
nothing. You don't need to wrap them in a check of your own.

A JavaScript update delivered over the air is checked against the native code the app was built with. When they
can't work together: `native_mismatch`, one line, messages off until the app is built again.

## 15. The Expo config plugin

```json
{ "expo": { "plugins": ["@clikgate/react-native-engage"] } }
```

- It takes no options: signing keys, languages and actions are given to `configure`, in one place.
- It changes no native file. Autolinking is all the native project needs.
- It warns at prebuild when the app sets `newArchEnabled: false`, for the app or for one platform.

## 16. How it is built to be safe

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
- **A breaker.** After three failures of its own in ten minutes, the package switches in-app messages off until
  the app starts again (`circuit_open`): its places close, and the native add-on is switched off too, so no pop-up
  shows either. An error in your own action handler, or a style of yours that can't be read, is yours: it never
  counts against the package.
- **The keys can't be swapped.** The public signing keys of the first `configure` hold for as long as the app
  runs. No later call, from any code in the app, can change the keys a message's signature is checked against.
- **Drawing is native.** Signatures, images, layout, time limits and drawing are the native add-ons', with their
  own checks. Message code runs outside React Native's own layout pass, and a place opens only when its message is
  ready.
- **Versions are checked at run time.** The package checks the Clikgate SDK's version and that its native code and
  JavaScript can work together, and stays off with one line when they don't fit.

## 17. Troubleshooting

Start with `ClikgateMessages.status().reason`:

| Reason | What to do |
|---|---|
| `unsupported_platform` | Nothing: messages run on Android and iOS only. |
| `old_architecture` | Switch the New Architecture on (`newArchEnabled=true` in `android/gradle.properties`, `RCT_NEW_ARCH_ENABLED=1` for `pod install`, or remove `newArchEnabled: false` from your Expo config), then rebuild. |
| `not_linked` | Rebuild the app after installing (`cd ios && pod install` first). Expo: use a development build or `npx expo prebuild`, not Expo Go. |
| `sdk_missing` | Install `@clikgate/react-native` and set it up, then rebuild. |
| `sdk_too_old` | Update `@clikgate/react-native` to 2.2.0 or later, then rebuild. |
| `sdk_too_new` | Update `@clikgate/react-native-engage` to a release that supports your Clikgate SDK. |
| `native_mismatch` | Build the app again, so its native code and JavaScript come from the same release of this package. An over-the-air update can't change native code. |
| `not_configured` | Call `ClikgateMessages.configure` at start, after `Clikgate.configure`, and wait for it. |
| `no_signing_keys` | Pass your organisation's public keys (`cgpk_...`) as `signingKeys`. A secret key (`cgsk_...`) is left out. |
| `native_refused` | The native side failed while it started. Look in the device log (Android Logcat, the Xcode console) for lines of the native add-on or of this package just before it, build the app again with the newest releases of both packages, and tell Clikgate if it stays. |
| `disabled` | Your app called `setEnabled(false)`. Call `setEnabled(true)`, or take the call out. |
| `circuit_open` | Read the log lines just before it: each names the step that failed. Messages come back at the next start. |

Messages are on but one doesn't show:

| What you see | What to check |
|---|---|
| No inline message | The place's `name` is exactly the one your team picked, and the place is on screen. |
| No pop-up | `<ClikgateOverlayHost />` is mounted, and the screen is reported (section 5) with the name your team picked. Quiet screens never get pop-ups. |
| A message with a button never shows | Its custom action is registered before `configure` (section 6). |
| Story circles show, but a tap on one opens nothing | `<ClikgateOverlayHost />` is mounted while the circles are on screen (sections 3 and 4). |
| A message shows its fallback instead of your value | The name is in `setLocalVariables` exactly as the message writes it, `onMessageValues` was given at this start of your JavaScript, it answers within 300 ms, and the value is text, not a number (section 7). |
| Wrong language | `setLanguage` is called when your app's language changes (section 8). |
| An empty gap around a place | The parent uses `gap`: give the place margins instead (section 4). |
| Scanning the dashboard's QR code doesn't ask to pair | Your app hands Clikgate links to the Clikgate SDK (the iOS and Android setup in [react-native.md](react-native.md)). For a person who opted out of tracking, pair with a code (section 10). |

`ClikgateMessages.setDebugLogEnabled(true)` explains in the device log why each message did or didn't show, with
internal IDs only. The native add-ons keep it to test builds. `ClikgateMessages.clearCache()` deletes the stored
messages and images and fetches them again, to try the first download. It is a tool for Test mode: it works while
your app's Clikgate SDK key is a test key (`cg_sdk_test_...`), and does nothing with a live key, so a call left
in your code never costs your users a download. Call it after `Clikgate.configure` and
`ClikgateMessages.configure` have answered; before that it does nothing.

### Jest

The package is published as ES modules. If your app's own Jest tests import it, let Jest transform it, as for
other React Native packages:

```js
// jest.config.js
transformIgnorePatterns: [
  'node_modules/(?!(react-native|@react-native|@clikgate/react-native|@clikgate/react-native-engage)/)',
],
```

## 18. Example app

`react-native-engage/example` (bare React Native 0.86.3): a home screen and a wallet screen with places for stories
(`home_stories`, and `wallet_stories` with `screen`) and for other messages (`home_top`, `home_bottom`,
`wallet_banner`), the overlay host with a switch to take it out (to see a story close and the circles stay), a
custom action (`open_wallet`), the language and off switches, pairing with a code from the dashboard, "Check my
setup" and "Clear cache". Its app variables (`first_name`, `balance`, `tier`) are named before `configure` in
`index.js`; the wallet screen's "App variables" panel signs a person in and out and sets how the function answers
(at once, after 200 ms, after 500 ms, with an error, or with a number instead of text), so each case of section 7
can be seen on a phone. Both packages are
linked from this repository (`example/react-native.config.js`), and Metro resolves them from their sources
(`example/metro.config.js`).

```sh
cd react-native-engage && npm ci --ignore-scripts && cd example && npm ci
CLIKGATE_SDK_KEY=cg_sdk_... CLIKGATE_SIGNING_KEYS=cgpk_test_...,cgpk_live_... \
npx react-native start --reset-cache

# Android (publishes the native SDK and the Clikgate Engage add-on to ~/.m2 first)
(cd ../../android && ./gradlew :clikgate:publishToMavenLocal :clikgate-messages:publishToMavenLocal)
(cd android && ./gradlew installDebug)

# iOS (the packages' pods carry the native SDK and the add-on, from their ios/BundledSDK)
npm run pods && npx react-native run-ios
```

The example reads its keys when Metro bundles it: `CLIKGATE_SDK_KEY`, and `CLIKGATE_SIGNING_KEYS`, your
organisation's public keys separated by commas. Without `CLIKGATE_SIGNING_KEYS` in-app messages stay off, and the
home screen says `no_signing_keys`. `CLIKGATE_API_BASE_URL` is only for running against another address of the
Clikgate API.

## 19. Development

```sh
cd react-native-engage
npm ci --ignore-scripts   # the Clikgate SDK is linked from ../react-native; its own build isn't needed here
npm test                  # Jest: the API, the guard, places, the overlay host, the bridge as text, the Expo plugin
npm run typecheck
npm run lint
npm run check:js          # the JavaScript's own share (minified, and as Hermes bytecode) and what importing the package costs
npm run build             # lib/ (bob) + plugin/build
```

The Question and Reveal blocks package has the same checks:

```sh
cd react-native-engage-blocks
npm test && npm run typecheck && npm run lint
npm run check:js          # its JavaScript's own share (1 KB) and that importing it runs nothing native
```

The package's own size in an app may be at most 150 KB: its JavaScript plus its native glue (the native add-ons
have budgets of their own). `npm run check:size` checks both platforms and fails when either wasn't measured.
The glue is measured from release builds of the example app, never from a debug build or by hand:

```sh
# Android: two release builds for arm64, shrunk by R8, with the package and without it (in example/android)
OUT="$(mktemp -d)"
./gradlew assembleRelease -PreactNativeArchitectures=arm64-v8a -Pclikgate.measure=true
cp app/build/outputs/apk/release/app-release.apk "$OUT/with.apk"
cp app/build/outputs/mapping/release/mapping.txt "$OUT/with.txt"
rm -rf build/generated/autolinking   # the list of linked packages is kept from build to build
CLIKGATE_MEASURE_WITHOUT=1 ./gradlew assembleRelease -PreactNativeArchitectures=arm64-v8a -Pclikgate.measure=true
cp app/build/outputs/apk/release/app-release.apk "$OUT/without.apk"
cp app/build/outputs/mapping/release/mapping.txt "$OUT/without.txt"
../../scripts/measure_glue_android.py --with "$OUT/with.apk" --with-mapping "$OUT/with.txt" \
  --without "$OUT/without.apk" --without-mapping "$OUT/without.txt"

# iOS: a Release build for a device with the linker's map (the command is at the top of the script),
# then, in react-native-engage (the add-on's files from ios/BundledSDK are reported apart and not counted):
scripts/measure_glue_ios.py example/ios/build/linkmap.txt

# Then, in react-native-engage, with the numbers they print:
node scripts/check_size.mjs --android-classes <bytes> --android-native <bytes> --ios-native <bytes>
```

The Android script fails when a build wasn't shrunk, when the package isn't in the first build or is in the
second, when the native add-on isn't whole in both, and when the two builds' JavaScript differs. On a machine
that builds one platform, `--platform android` (or `ios`) checks that one. `--write-changelog` writes the measured sizes into the
changelog's "Size in an app" line: that line is never written by hand.

After an intended change of the public API: `UPDATE_API_SNAPSHOT=1 npx jest publicApi`. After a change of the
native code or the specs, `scripts/check_ios_glue.sh` type-checks the Swift without a build, and
`npm run clean` removes build output an older build left behind (autolinking reads the package's `lib/` too).
