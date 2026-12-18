# Setup command (`npx @clikgate/setup`)

Source: `cli/` in this repository. Licence: **MIT** (`cli/LICENSE`), unlike the mobile SDKs in this repository, which are Apache 2.0.

The command sets up Clikgate in a Flutter, React Native, Expo, native Android or native iOS app project. It shows every change as a diff and asks once before writing anything. It only ever uses the **test** SDK key. App links use the app's own **link subdomain** (`yourapp.ciz.to`, or `yourapp.ciz.ng` on the Free plan, and `yourapp.dev.ciz.to` in **debug builds only**) plus the organisation's verified custom domains, never a shared domain.

- npm package: **`@clikgate/setup`**, bin **`clikgate-setup`**. The documented command is `npx @clikgate/setup`; Flutter projects can use `dart run clikgate_flutter` instead (no Node.js, [below](#flutter-projects-dart-run-clikgate_flutter)).
- Node 18 or newer. One bundled file (`dist/cli.cjs`, built with tsup) with no runtime dependencies to install.
- No telemetry. The only network calls go to the Clikgate API (`https://api.clikgate.com`, or `--api-url`), and only after the person signs in. Offline mode makes none. The `signing` commands are the exception, [below](#message-signing-npx-clikgatesetup-signing): `init --vault` talks only to your own cloud (through its command-line tool and its key API), and `revoke` and `dev` use your server API key.

## Commands, flags, exit codes

```
Set up Clikgate in this app project.

Usage
  npx @clikgate/setup [options]          interactive setup
  npx @clikgate/setup doctor [options]   checks and certifies readiness; --fix fixes what it safely can
  npx @clikgate/setup website [options]  add the web script (and, with your own server, the /cg/keep route)
  npx @clikgate/setup signing <command>  in-app message signing: init, revoke, dev, check (signing --help)

Options
  --dry-run          show the plan and diffs, change nothing
  --yes              apply without the confirmation prompt (diffs are still printed)
  --cwd <path>       project folder (default: current)
  --platform <flutter|react-native|expo|android|ios>   skip detection
  --app <app_id>     use this Clikgate app
  --sdk-key <cg_sdk_test_…> --domain <host>[,<host>]   offline mode: no sign-in. Hosts: your app's
                     link subdomain (yourapp.ciz.to, or yourapp.ciz.ng on the Free plan; debug
                     builds get yourapp.dev.ciz.to) and custom domains, never a shared domain
                     (ciz.to, ciz.ng, dev.ciz.to)
  --json             machine-readable output (doctor only)
  --fix              doctor: fix what it safely can: app links in your project files, and your
                     keys, debug app IDs and Team ID in Clikgate (adds; asks before removing)
  --play-signing-sha256 <SHA-256>   doctor --fix: add Play's app signing key to the live keys
  --api-key <cg_live_…|cg_test_…>   doctor without signing in (CI): a secret API key with the
                     apps:read scope (apps:manage for --fix); prefer the CLIKGATE_API_KEY environment variable
  --require <cells>  doctor: exit 1 unless these readiness cells are ready (live-release,
                     test-debug, test-release, live-debug or all); with --strict, no warnings
  --test-build-url <https url> | android=<url>,ios=<url>
                     setup: where teammates get your test build (TestFlight public link, Firebase
                     App Distribution, Play internal app sharing); test links go there without the app
  --in-app-messages, --no-in-app-messages
                     setup: add the Clikgate Engage package (in-app messages), or not, without asking
  --api-url <url>    for Clikgate's own development
  --no-install       don't run the package manager (you run it yourself)
  --no-wait          doctor: don't wait for the first event from your app
  --website-server <nextjs|express|laravel|django|spring-boot|aspnet-core|go|wordpress|shopify|none>
                     website: skip detection and the "own server" question (none: no route)
  --web-key <cgw_test_…>   website: the publishable web key for a new script tag
  --no-color, --verbose, --version, --help

Exit codes: 0 success, 1 problems found or a step failed, 2 cancelled, 3 sign-in failed.
Docs: https://clikgate.com/docs/setup-command
```

This is `--help`, printed from `cli/src/args.ts`. `--no-install` and `--no-wait` are needed for CI, for AI assistants, and while the SDK packages aren't on the registries yet. `--domain` is also accepted by `doctor`, where it gives the live domains every release build must cover.

The device sign-in prints "If your account uses two-factor sign-in, the page also asks for your authenticator code (or a recovery code)." The code is entered on the browser approval page (`POST /v1/cli/device-codes/{user_code}/approve` takes `two_factor_code` or `recovery_code`); polling `/v1/cli/token` is unchanged, and after a minute of `authorization_pending` the command reminds the person to approve in the browser.

| Exit code | Meaning |
|---|---|
| 0 | success (doctor: no check failed; warnings allowed) |
| 1 | problems found, or a step failed (including bad flags, no project, a live key in offline mode) |
| 2 | cancelled (answered no, or no `--yes` in a non-interactive shell) |
| 3 | sign-in failed (denied, expired, or rejected) |

## Flutter projects: `dart run clikgate_flutter`

Flutter developers run the same command without Node.js.

```
flutter pub add clikgate_flutter     # dart run only finds packages that are in pubspec.yaml
dart run clikgate_flutter            # = npx @clikgate/setup   (also: dart run clikgate_flutter:setup)
dart run clikgate_flutter:doctor     # = npx @clikgate/setup doctor
```

With fvm: `fvm dart run clikgate_flutter`. Every flag above works the same way. `dart pub global activate` doesn't
work for packages that depend on the Flutter SDK, so it isn't offered. Setup sees the dependency `flutter pub add`
wrote and reports it as already set up (an older constraint than `SDK.flutter.minimum` becomes a manual step).

- **One codebase.** `scripts/build_setup_binaries.sh` builds `cli/dist/cli.cjs` with the cli's own build, then
  compiles it with Bun (`npx --yes bun@<pinned>`, `build --compile`) into self-contained executables:
  `cli/dist/bin/clikgate-setup-<version>-<darwin-arm64|darwin-x64|linux-x64|linux-arm64|windows-x64>[.exe]`
  and their release assets `….gz` (`gzip -9n`), plus `SHA256SUMS` (both). x64 builds use Bun's baseline target
  (no AVX2); Linux builds need glibc. The binaries are 90–116 MB (mostly the Bun runtime); the downloads are
  41 MB (darwin-arm64), 43.5 MB (darwin-x64), 52 MB (Linux) and 55 MB (Windows). Builds are reproducible. On macOS the darwin binaries are ad-hoc signed
  (Apple silicon needs a signature); they aren't notarised, which is fine because a file downloaded by
  `dart run` has no quarantine attribute, so Gatekeeper doesn't check it.
- **The pub package carries the checksums.** The script writes `flutter/lib/src/setup_runner/setup_binaries.g.dart`
  (version, and per platform the sha256 of the `.gz` and of the binary, from `SHA256SUMS`).
  `scripts/check_cli_sdk_versions.mjs` fails when its version isn't `CLI_VERSION`, when a platform is missing,
  or when a hash differs from a file present in `cli/dist/bin`.
- **Runner** (`flutter/bin/{clikgate_flutter,setup,doctor}.dart`, code in `flutter/lib/src/setup_runner/`,
  not exported; pure Dart, no Flutter imports): picks the platform from `Abi.current()` (Windows on Arm uses
  the x64 binary), downloads
  `https://github.com/clikgate/clikgate-mobile-sdk/releases/download/setup-v<version>/<asset>.gz` once to a
  temp file, checks the sha256 of the `.gz`, unpacks it (streaming, `dart:io` gzip) to a second temp file,
  checks the binary's sha256, makes it executable and renames it into `~/.clikgate/setup/<version>/`
  (Windows: `%LOCALAPPDATA%\clikgate\setup\<version>\`). Later runs reuse the cached binary while its hash
  (the binary hash) still matches. It runs the binary in the current folder with the terminal attached
  (prompts work), passes every argument through and exits with its exit code. The child gets
  `CLIKGATE_SETUP_COMMAND=dart run clikgate_flutter` (kept when already set, e.g. `fvm dart run
  clikgate_flutter`), so `--help`, the "Run `…`" hints and doctor's fixes (also in `--json`) name
  `dart run clikgate_flutter` / `dart run clikgate_flutter:doctor` instead of npx (`cli/src/command.ts`). Its own messages (download progress) go to stderr,
  so `doctor --json` keeps stdout for the report. Nothing else is sent anywhere.
- **Failures:** on an unsupported platform or a failed download it exits 1. When `node` is on PATH it prints
  `npx @clikgate/setup@<version> <same args>` but doesn't run it. Otherwise it links to the docs and the manual
  steps. A checksum mismatch is never run, and there is no fallback for it.
- **Overrides** (testing, offline): `CLIKGATE_SETUP_BINARY=<path>` runs that binary (no download, no hash
  check); `CLIKGATE_SETUP_BASE_URL=<url>` downloads `<url>/<asset>.gz` instead (still verified).

## What it does

1. **Detect** the project. `pubspec.yaml` with Flutter → Flutter. `package.json` with `expo` and an app config → Expo; when `android/` and `ios/` exist, their native files are edited too. `package.json` with `react-native` and no `expo` → React Native. A Gradle app module with no `package.json`/`pubspec.yaml` → Android. An Xcode project with neither → iOS.
   - When the folder has none of these, it looks up to three folders down (monorepos such as `apps/mobile`).
   - Several candidates → it asks which one. Nothing found → it explains and exits 1.
   - The package manager comes from the lockfile, found up to the repository root: bun, pnpm, yarn, or npm.
2. **Working tree.** Uncommitted git changes → it warns and asks ("Continue anyway?", default no). Outside a git repository, every file about to change is first copied to `.clikgate-setup-backup/<timestamp>/`, with a `README.txt` that lists the new files to delete.
3. **Sign in** with the RFC 8628 device flow. It prints the URL and code, opens the browser when it can (never in CI or over SSH), and polls `/v1/cli/token` at `interval`, adding 5 seconds on each `slow_down`.
   - The `cg_cli_` token stays in memory only: never printed, logged or written.
4. **Apps.** It reads the Android `applicationId` (Expo: `android.package`) and the iOS `PRODUCT_BUNDLE_IDENTIFIER`/`DEVELOPMENT_TEAM` (Expo: `ios.bundleIdentifier`/`appleTeamId`), and asks when there are several (flavours, configurations).
   - It matches existing apps or offers to create them. Android needs a signing SHA-256 to be created (the debug key is enough: it is sent as a test key); iOS needs the Team ID.
5. **Signing details.** It reads the debug keystore SHA-256 with `keytool`: the module's own keystore (React Native templates ship one), else `~/.android/debug.keystore`. When keytool or the keystore is missing and the app has no test keys, it asks for the key to be pasted.
   - The debug key goes to `test_sha256_cert_fingerprints` (the app's test keys). Clikgate lists test keys only in the app-links file of the test host `yourapp.dev.ciz.to`, never on live hosts. When the debug key is also in the live list (older setups), a manual step says to remove it there; the command never removes keys.
   - It asks for the Play App Signing SHA-256 (Play Console › your app › App integrity › App signing, in older menus Setup › App signing › App signing key certificate › SHA-256; or search Play Console for 'App signing'), or adds a reminder. Release keys go to `sha256_cert_fingerprints`.
   - **Test build IDs.** A debug build with its own app ID goes to `test_identifiers`: Android `applicationIdSuffix` or `applicationId` in the `debug` build type (Groovy `debug {` or Kotlin `getByName("debug") {`), iOS a Debug configuration whose `PRODUCT_BUNDLE_IDENTIFIER` differs from Release. Flavours and IDs computed in Gradle code aren't read.
   - **Test build link** (`test_build_url`): `--test-build-url`, else, in a terminal without `--yes`, it asks once per app when Clikgate has none ("Where do teammates get your Android test build? …", https only, Enter skips). Test links opened without the app go there instead of the store.
   - Everything is sent with one `PATCH /v1/apps/{id}` per app, add-only (existing + new; the server merges fingerprint and test-ID lists for the setup command's token). The Team ID is sent when Clikgate doesn't have it.
6. **Link domains**. Each app's hosts come from `GET /v1/apps/{id}` `app_link_domains`: `release` is the app's live subdomain (`yourapp.ciz.to`; on the Free plan `yourapp.ciz.ng`) plus the organisation's active custom domains, `debug` the test subdomain (`yourapp.dev.ciz.to`, every plan). An app subdomain under `ciz.ng` is not a shared domain: the shared-domain check is an exact match on the four hosts. They never contain a shared domain (`ciz.to`, `ciz.ng`, `dev.ciz.to`), and the command filters them out anyway.
   - **Unconfirmed subdomain** (older apps carry a suggestion, `link_subdomain_confirmed: false`): it asks `Use "<name>"?`. No → it asks for another name, checks it with `GET /v1/link-subdomains/availability` (showing the reason and a suggestion), and confirms with `PATCH /v1/apps/{id} {"link_subdomain": "<name>"}`. `--yes` confirms the suggestion. Skipping it leaves a manual step and no app links for that app. `--dry-run` uses the suggestion without confirming.
   - Each platform's files get only its own app's hosts (the Android and iOS apps may have different subdomains; one app's subdomain files don't list the other). The start-up code's `linkDomains` lists every platform's release hosts and the first test subdomain; the SDKs add the rest from `/v1/sdk/config`.
   - With two or more custom domains it lets the person deselect some (release builds). The app subdomain always stays.
   - The old shared-domain opt-in (`sdk-settings` `shared_domain_app_links` / `test_domain_app_links`) is gone: the backend ignores those settings.
   - Shared domains already in the project (older setups) are never removed by the command: each becomes a manual step "remove this: shared domains can't open your app", and doctor warns about them.
   - **App Store ID** (iOS app without one): it looks the bundle ID up in Apple's public App Store directory (`itunes.apple.com/lookup`, storefronts us, ng, gb). Found → "Found "<name>" on the App Store (id…). Send visitors without the app there? (Y/n)", then `PATCH /v1/apps/{id}` with `ios_app_store_id` and `store_url` (`https://apps.apple.com/app/id…`; the setup token may always set `store_url`). Not found (not published yet) → a manual step: run setup again after launch, or add it in the dashboard.
   - **URI scheme** (`<scheme>://`, for the link page's "Open in app" when a link doesn't open the app by itself): the one Clikgate already has, else one the project registers (Info.plist `CFBundleURLTypes`, AndroidManifest VIEW filters, Expo `scheme`; other SDKs' schemes such as `fb…` or `com.googleusercontent.…` are ignored), else a suggestion from the link subdomain (`tango-fuel-lite-3` → `tangofuellite3`). It asks `URI scheme [<suggestion>] (Enter to accept, a name, or "skip")`; `--yes` accepts. The plan adds a `CFBundleURLTypes` entry to every Info.plist of the app target and a VIEW/DEFAULT/BROWSABLE intent filter (no `autoVerify`) to the launcher activity; Expo gets `scheme` in `app.json`. After the files are written, `PATCH /v1/apps/{id} {"uri_scheme": …}` on each app (never before, so "Open in app" can't point at a scheme the app doesn't register).
   - **Website** (where computer visitors of the download link go): the one Clikgate already has, else it asks `Your company's website, for visitors on a computer (e.g. acme.com, Enter to skip)` (`acme.com` becomes `https://acme.com/`; http, IP addresses and Clikgate's own link domains are refused and it asks again). Saved with `PATCH /v1/apps/{id} {"website_url": …}` on the apps. `--yes` never asks. Skipped: computers see a Clikgate page with the store buttons.
   - **Download link** (after the files are written, not with `--dry-run`): `POST /v1/apps/{id}/download-link` once per link subdomain (an iOS and Android app sharing one get one link). The summary prints `https://<link subdomain>/download` and what phones and computers get, plus a note when the iOS app isn't on the App Store yet. The link is always live and an ordinary link the organisation may edit; a repeat never undoes edits, and a paused or archived link is reported, not turned back on. An older Clikgate API without download links: nothing is asked or printed.
7. **In-app messages.** In-app messages ship in a separate add-on, **Clikgate Engage**, next to the unchanged
   Clikgate SDK. In a terminal setup asks "Do you want in-app messages?" (default no) and adds the package only on
   yes: `clikgate_engage` (Flutter), `@clikgate/react-native-engage` (React Native and Expo),
   `com.clikgate:clikgate-engage` (Android, as a plain coordinate also when the project uses a version catalog),
   or, for native iOS, a manual step to add the `ClikgateEngage` product of the Clikgate Swift package (Swift module
   `ClikgateMessages`; Swift Package Manager only, also in apps that use CocoaPods). It then adds a
   manual step for the signing keys, with the app line: `import ClikgateMessages` and
   `ClikgateMessages.configure(signingKeys: […])` on iOS, `ClikgateMessages.setSigningKeys(listOf(…))` on Android.
   `--in-app-messages` / `--no-in-app-messages` answer without asking; `--yes` and non-interactive runs mean no.
   When the project already has the package, it isn't asked again.
8. **Plan, diff, confirm.** Steps already done show `✓ already set up`. Then it asks "Show full diff? (Y/n)" and "Apply? (y/N)". `--dry-run` prints the plan and the diffs and exits 0. `--yes` prints the diffs and applies.
9. **Apply,** then run the package install:
   - `flutter pub get`, or `npm`/`yarn`/`pnpm`/`bun install`;
   - React Native and Expo with an `ios/` folder: `pod install` (or `bundle exec pod install` with a Gemfile), asking
     first, when CocoaPods is on PATH.
   - On failure it stops, lists the changed and new files, and prints how to undo: `git checkout -- …` or the backup folder, plus the new files to delete. Exit 1.
10. **Verify** with `doctor` (and Clikgate's setup check when signed in). Then it waits for the first test event ("Waiting for the first event from your app… (up to 5 minutes, press Enter to skip)").
11. **Summary:** what changed, what was already set up, the manual steps with snippets, reminders, and next steps.
    - Next steps: create a link; go live by replacing the test key at `<file>:<line>` with the live key for release builds (the command never handles the live key); send goals with the one `goal()` method, for example `Clikgate.goal("purchase", reference = "T123456", provider = Provider.PAYSTACK)` on Android (a Payment goal waits until the payment provider or the business's server confirms it); identify signed-in users (optional): Path A by default (a token from the server's `createIdentityToken(user.id)` passed to `identifyUser(...)`), Path B mentioned (send the installation ID from `getInstallationId()` to the server), with the link https://clikgate.com/docs/identify-users. Step 4 of the summary prints it.
    - The last line is **"Clikgate sees every click. Setup complete."**

### Dependencies

The command writes the dependency into the manifest itself, so the diff shows it and a re-run sees it. Then it runs the package manager to resolve it:

- `pubspec.yaml`: `clikgate_flutter: ^2.1.0`, then `flutter pub get`;
- `package.json`: `@clikgate/react-native: ^2.1.0`, in alphabetical position, then `<pm> install`. Expo uses the same path (`npx expo install` adds nothing for packages outside Expo's bundled list);
- Gradle: `implementation("com.clikgate:clikgate-android:2.1.0")` (Kotlin DSL), `implementation 'com.clikgate:clikgate-android:2.1.0'` (Groovy), or a version-catalog entry `clikgate-android` plus `implementation(libs.clikgate.android)`;
- Native iOS: Swift Package Manager only, also in apps that use CocoaPods. CocoaPods' public pod repository stopped
  taking new versions, so it has the `Clikgate` pod only up to 2.1.7 and never had the in-app messages add-on. The
  command never writes a Clikgate pod. Pod lines an earlier version of it wrote (inside its own
  `# clikgate-setup:start` / `# clikgate-setup:end` block) are taken out, with a reminder to run `pod install`;
  Clikgate pod lines the app wrote itself are left alone, with a manual step to remove them. `doctor` warns
  (`sdk.version`) when the app has the Clikgate pod and not the Swift package.
- An existing, older constraint is never rewritten: setup lists it as a manual step ("Update clikgate_flutter … to ^2.1.0") and doctor warns (`sdk.version`, minimum 2.1.0 for Flutter, React Native, Android and iOS).
- The SDKs' `platformDomainBrowserFallback` option (default on) is never written.
  - Native iOS: it prints the Xcode "Add Package Dependencies" steps for `https://github.com/clikgate/clikgate-ios-sdk` (from the current SDK version) as a manual step, with or without a Podfile. The step names the `ClikgatePush` product for apps Clikgate sends flow pushes for; an app whose Swift code already calls `handlePushOpened` or `setPushOptOut` without that product gets a step of its own to add it. It doesn't edit Swift package references in `project.pbxproj`: they are several linked objects, and a partial edit breaks the project.

## Websites: `npx @clikgate/setup website`

Adds the Clikgate web script to a website and, when the site has its own server, the `/cg/keep` route that saves
the click ID from that server. Safari, and every browser on iPhone, keeps a click ID saved by a script for up to
7 days (sometimes less); when the server saves it, it lasts as long as the business chooses, up to the
browser's limit.

- **Script tag:** finds the existing Clikgate script tag, or adds one to the site's layout, and adds
  `data-server-endpoint="/cg/keep"` when a keep route is added. `--web-key cgw_test_…` sets the publishable key
  for a new tag.
- **Server detection** from the project's files: Next.js and Express (`package.json`), Laravel (`composer.json`
  requiring `laravel/framework`, or `artisan`), Django (`manage.py`, or `django` in `requirements.txt`,
  `pyproject.toml` or `Pipfile`), Spring Boot, ASP.NET Core (`*.csproj`), Go (`go.mod`), WordPress (`wp-config.php` or
  `wp-content/`) and Shopify themes (`config/settings_schema.json` with `layout/theme.liquid`). When it can't tell,
  it asks "Does your website have its own server?".
- **Keep route:** added for Next.js, Express, Laravel, Django, Spring Boot and ASP.NET Core, using the server SDK's
  keep route. For Go the command changes no files: it shows the `client.ClickIDs.KeepHandler` lines to mount at
  `/cg/keep`. WordPress and Shopify get no route: the Clikgate plugin and app keep the click ID themselves.
- `--website-server <nextjs|express|laravel|django|spring-boot|aspnet-core|go|wordpress|shopify|none>` skips detection
  and the question (`none`: script only, no route).
- As everywhere else, every edit is shown as a diff first; `--dry-run` and `--yes` work the same way.

## Message signing: `npx @clikgate/setup signing`

Every in-app message is signed by the organisation's own server, and apps show only messages signed with the
organisation's keys. These commands help with the keys. They use the open-source signing core,
`@clikgate/signing` (bundled into the command), so keys, key vault references and notices are exactly what the
server SDKs read.

**No command creates secret keys.** Secret keys are made in the dashboard, in the person's own browser:
**Settings › In-app messages › Signing › Create signing keys**. `signing keygen`, `signing create-keys`,
`signing init --secret` and the like print that path and exit 1. `signing init` without `--vault` prints it too,
and writes the commented settings file (`clikgate-signing.yaml`, the core's built-in rules written out) when there
is none.

### `signing init --vault gcp|aws|azure`

Creates a main (live), a backup and a test key inside the organisation's own key vault, with the engineer's own
cloud login, and sends nothing to Clikgate.

1. **Checks first:** the cloud's command-line tool is installed and signed in (`gcloud auth list`, `aws sts
   get-caller-identity` with AWS CLI version 2, `az account show`), the project, region or vault exists, and
   which keys an earlier run already made (those are used, not made again). Missing values are asked for in a
   terminal; outside one, the flag is named.
2. **Shows the plan** (every key, where it goes, what the signer may do) and asks once. `--dry-run` stops here;
   `--yes` skips the question. When the backup would sit with the main key, it warns, and in a terminal asks
   again: keep the backup in another project, account or vault with stricter access.
3. **Creates the keys**, never exportable, with deletion protection:

   | | Keys | Deletion protection | The signer (`--signer`) gets |
   |---|---|---|---|
   | Google Cloud KMS | key ring `clikgate` (`--key-ring`), keys `live`, `test`; `backup` in `--backup-project`. `EC_SIGN_ED25519` (or P-256), software or `--hsm` | Cloud KMS keys can't be deleted; destroying a version waits 120 days | `roles/cloudkms.signer` and `roles/cloudkms.publicKeyViewer` on `live` and `test` |
   | AWS KMS | `alias/clikgate-signing-<role>`, `ECC_NIST_EDWARDS25519` (or `ECC_NIST_P256`); backup in the account of `--backup-profile` | the key policy refuses `kms:ScheduleKeyDeletion` to everyone | a grant for `Sign` and `GetPublicKey` on the live and test keys |
   | Azure Key Vault | `clikgate-signing-<role>`, EC P-256 (`EC-HSM` in a Premium vault), operations `sign` and `verify` only; backup in `--backup-vault-name` | the vault's purge protection is turned on (it can't be turned off) | "Key Vault Crypto User" on the live and test keys (or `get` and `sign` in an access-policy vault) |

   The signer gets nothing on the backup key: it is used only to revoke the main key.
4. **Reads the public keys back** through the signing core's own key vault adapters, as the servers will.
5. **Writes `clikgate-signing.yaml`** with the starter rules, `organization` (`--org`), the live and test key
   references under `keys`, the backup reference in a comment the signing servers don't load, and the three
   public keys under `public_keys`. Never a private key. An existing file without keys gets the block added at
   its end; one that already lists keys is left alone and the block is printed.
6. **Prints** the three `cgpk_…` public keys, the app lines that go with the Clikgate Engage package (`import
   ClikgateMessages` and `ClikgateMessages.configure(signingKeys: […])` on iOS,
   `ClikgateMessages.setSigningKeys(listOf(…))` on Android), where to enter them in Clikgate
   (Settings › In-app messages › Signing › Key vault), and how the servers load the file
   (`CLIKGATE_SIGNING_RULES=clikgate-signing.yaml`).

### `signing revoke --key live`

For a main key that is lost or exposed. It builds the revocation notice for the main key, signs it with the
backup key, and sends it to Clikgate (`POST /v1/signing/revocations`) with the **live** server API key
(`CLIKGATE_API_KEY`, or `--api-key`). Apps then refuse everything signed with the main key, and the backup key
signs instead, with no app release.

- The backup key comes from `CLIKGATE_SIGNING_BACKUP_KEY` (a secret key or a key vault reference), the settings
  file, or `--backup-key <key vault reference>`. Secret keys are never taken on the command line.
- The main key is named by the settings file's `public_keys`, `CLIKGATE_SIGNING_KEY`, or `--key-id <key ID or
  cgpk_live_…>` when it is lost. The organisation comes from `--org`, the settings file, or else Clikgate's answer for the API key
  (`GET /v1/signing/whoami`).
- It shows what will happen and that it can't be undone, and sends only after the key ID is typed. Outside a
  terminal it refuses. `--print-only` makes and prints the notice without an API key and sends nothing.
- Afterwards it prints the notice and what to change on the servers: the backup key in the main key's place, and
  for a key vault, the command that lets the signer use the backup key. Only the main key can be revoked
  (`--key live`); a lost backup key needs a new app release.

### `signing dev`

A test signer for a developer's own computer. It connects out to Clikgate with a **test** server API key
(`CLIKGATE_API_KEY=cg_test_…`), like a server SDK in automatic mode, and signs Test requests (Test messages,
"Preview on my phone", "Show now") with the test key only (`CLIKGATE_SIGNING_TEST_KEY`, or the test key in the
settings file), under the same rules. It refuses a live API key, ignores any live or backup key in the
environment, prints each request and its decision, and runs until Ctrl-C.

### `signing check`

Loads the keys and the rules as a server SDK would (the settings file's keys, else the environment), reading key
vault keys with the engineer's cloud login, then prints the start-up line and the public keys. It signs nothing,
sends nothing, and exits 1 when signing would be off or the set-up is wrong.

Tests (`cli/test/signing.test.ts`) play the three clouds' command-line tools and key APIs with in-memory keys
(`cli/test/signingFakes.ts`), and Clikgate's API with stand-ins. No test reaches a real cloud.

## What gets changed

All edits use real parsers. Inserted code sits between `// clikgate-setup:start` and `// clikgate-setup:end`; manifests use `<!-- … -->` and Podfile/Gradle use their own comment syntax. Existing code, intent filters and entitlements are never removed or reordered. Source files are edited only in recognised template shapes; anything else becomes a manual step with the exact snippet.

| Platform | App links | Start-up code |
|---|---|---|
| Flutter | `android/app/src/main/AndroidManifest.xml`: a verified `https` filter on the launcher activity for the live domains, plus `flutter_deeplinking_enabled=false` so Flutter's own router doesn't also push the link. `src/debug/AndroidManifest.xml`: the test subdomain (`yourapp.dev.ciz.to`). `ios/Runner/Runner.entitlements` (Release, Profile) and `RunnerDebug.entitlements` (Debug, which adds the test subdomain), each linked with `CODE_SIGN_ENTITLEMENTS`. `Info.plist`: `FlutterDeepLinkingEnabled=false` | `lib/main.dart`: imports, `main` made `Future<void> … async`, `WidgetsFlutterBinding.ensureInitialized()` (unless already there) and `await Clikgate.configure(...)` before `runApp` |
| React Native | the same native edits in `android/` and `ios/`. iOS link forwarding is checked: the RN 0.88 template's `SceneDelegate` forwards to `RCTLinkingManager`, which the module observes; otherwise a manual step | `App.tsx`/`App.js`: `Clikgate.configure(...)` after the imports and an `onDeepLink` listener in a `useEffect` |
| Expo | `app.json`: `["@clikgate/react-native", {"linkDomains": ["yourapp.ciz.to", ...], "testLinkDomain": "yourapp.dev.ciz.to"}]`. `app.config.js/ts` is code: the entry is shown as a manual step. With `android/`/`ios/` present, the native files are edited as for React Native. A reminder says to make a new development build | `src/app/_layout.tsx` / `app/_layout.tsx` (Expo Router) or `App.tsx` |
| Android | main manifest (live) and debug manifest (the test subdomain). Other existing debug-based source sets (e.g. React Native's `debugOptimized`) get it too | `Application.onCreate` after `super.onCreate()`. Without an `Application`, it creates `ClikgateApplication.kt` and registers it in the manifest. `MainActivity`: `Clikgate.handleIntent` in `onCreate` and a new `onNewIntent` |
| iOS | Release and Debug entitlements as above | SwiftUI `@main App`: `init()` with `Clikgate.configure`, and `.onOpenURL` / `.onContinueUserActivity` on the root view. UIKit: `didFinishLaunching`, plus `SceneDelegate` forwarding (launch options, `scene(_:continue:)`, `scene(_:openURLContexts:)`), or the AppDelegate URL methods without scenes |

**Android backup rules** (Flutter, React Native, Expo with `android/`, Android). The SDK's manifest points `android:fullBackupContent` and `android:dataExtractionRules` at rules that keep Clikgate's installation ID and queue out of Auto Backup and device transfer (a restored app is a new installation). When the app's own `<application>` declares either attribute (every Android Studio template does), the manifest merge would fail, so setup:
- adds the three excludes (`sharedpref` `clikgate.prefs.xml`, `database` `clikgate_events.db` and `clikgate_events.db-journal`) to the app's `res/xml/<name>.xml`, in `<full-backup-content>` and in both `<cloud-backup>` and `<device-transfer>` of `<data-extraction-rules>` (a missing section is added with only the excludes, which keeps Android's default for everything else; a missing file is created);
- lists the declared attributes in `tools:replace` on `<application>` (keeping what's there; `xmlns:tools` is added when missing), so the app's files, now with the excludes, are used.
Excludes already present are left alone, so a second run changes nothing. An attribute that isn't an `@xml/` reference, or a file that doesn't parse, becomes a manual step. Apps that declare neither attribute need nothing: the SDK's rules apply.

**Uninstall tracking (iOS: Flutter, React Native, Expo with `ios/`, iOS).** The SDKs get a push token by themselves (`automaticPushToken`, default on) once uninstall tracking is on in the dashboard; users are never asked for notification permission. So setup:
- adds `aps-environment` (the Push Notifications capability) to the entitlements it already edits: `development` in the Debug file, `production` in the Release/Profile file. It does this **always**: the CLI token can't see whether uninstall tracking is on, and the entitlement alone asks nothing and shows nothing. An existing value is kept. A reminder says that manual signing needs Push Notifications on the App ID and new profiles. Projects without link domains get it in the entitlements files their configurations already use (none: a manual step);
- adds the one line that hands the APNs token to Clikgate to a UIKit AppDelegate, Swift or Objective-C (`.m`/`.mm`), when it's missing: in `application(_:didRegisterForRemoteNotificationsWithDeviceToken:)` (added when the AppDelegate doesn't have it; Expo's `ExpoAppDelegate` gets a `public override` that calls `super`). iOS apps call `Clikgate.shared.setPushToken(deviceToken:)`, React Native and Expo `ClikgateRN.setPushToken(deviceToken:)`. A file that already forwards the token is left alone. Flutter: nothing (the plugin is an application delegate and forwards the token itself). SwiftUI apps without an AppDelegate: a manual step with an `@UIApplicationDelegateAdaptor` snippet. Expo without `ios/`: the config plugin adds the line and the entitlement on prebuild.

The SDK's own `linkDomains` include the test subdomain only in debug builds too: Dart `kDebugMode`, JS `__DEV__`, Android `FLAG_DEBUGGABLE`, Swift `#if DEBUG`. When a project has separate Android and iOS apps with different test keys, the code picks the key per platform (`defaultTargetPlatform` / `Platform.OS`).

## doctor

`npx @clikgate/setup doctor [--json] [--domain …] [--app …] [--no-wait] [--fix [--play-signing-sha256 <SHA-256>]] [--require <cells> [--strict]]` checks the project and Clikgate, prints a readiness certificate, and fixes what it safely can with `--fix` (below). The Flutter runner runs the same binary: `dart run clikgate_flutter:doctor`.

- **Project checks:**
  - the SDK dependency and its version against the minimum;
  - the start-up code;
  - the SDK key in use, test or live, masked as `cg_sdk_test_abcd…`, per build type: both keys behind a build-type switch (`kReleaseMode`/`kDebugMode`, `__DEV__`, `BuildConfig.DEBUG`, `#if DEBUG`, or per build type in `build.gradle`) pass. Only the test key adds `sdk.key.release` ("Release builds use the test SDK key", warn, blocks live·release); only the live key adds `sdk.key.debug` (blocks test·debug). Keys read from elsewhere (`String.fromEnvironment`, react-native-config, xcconfig) are found in the config files that hold them (`--dart-define-from-file` JSON, `.env*`, `.xcconfig`, `.properties`, up to 4 folders deep): each file's build comes from its name (`prod`/`production`/`release`/`live`/`store` against `dev`/`debug`/`development`/`staging`/`local`/`test`/`qa`) or, when the name doesn't say, from the Makefile, package.json, `.vscode/launch.json` (`flutterMode`) or CI files that pass it (`flutter build …` = release, `flutter run` = debug); the warning names the file. The command never handles live keys, so these get steps, not a fix;
  - every release manifest (main + non-debug source sets, `autoVerify="true"` https filters) and every release configuration's entitlements cover every live host. Signed in, the hosts come from Clikgate's `app_link_domains` per platform (release = live hosts, debug = the test host); a live host in a filter without `autoVerify` is named;
  - `ios.developer_mode.<configuration>`: `applinks:<host>?mode=developer` in a release configuration fails (App Store and TestFlight builds ignore those entries);
  - the app's test subdomain (`*.dev.ciz.to`) is in debug builds and never in release builds (it fails if it is);
  - no shared domain (`ciz.to`, `ciz.ng`, `dev.ciz.to`) in any manifest, entitlements file or Expo plugin entry: `android.shared_domains`, `ios.shared_domains`, `expo.shared_domains` warn "remove this: shared domains can't open your app";
  - a Free plan app subdomain (`yourapp.ciz.ng`) passes like `yourapp.ciz.to`: only the bare shared hosts warn;
  - every configuration's `CODE_SIGN_ENTITLEMENTS` file exists and parses;
  - the Expo plugin entry;
  - uninstall tracking on iOS (warnings): `ios.push.aps_environment` (every configuration's entitlements have `aps-environment`) and `ios.push.token_forward` (an AppDelegate passes the APNs token to Clikgate; not checked for Flutter, whose plugin does it);
  - `android.backup_rules` (only when the app declares its own `android:fullBackupContent` / `android:dataExtractionRules`): `tools:replace` lists them and each rules file excludes Clikgate's files; it fails otherwise (the manifest merge would fail, or the installation ID would be backed up).
- **Clikgate:** in a terminal it offers to sign in. It then reads `GET /v1/cli/setup-check` per app and shows a ✓/✗ and a fix for each domain's AASA/assetlinks.
  - Only the file that applies to the app's platform is judged (`applies: true`).
  - `domains[]` holds the app's live and test subdomains plus the custom domains (shared domains are no longer checked), so doctor checks that the app subdomain's AASA / assetlinks contain the app.
  - `clikgate.<platform>.link_subdomain` passes for a confirmed subdomain and fails with `link_subdomain_not_confirmed` (fix: confirm it in the dashboard or rerun setup).
  - It also shows the fingerprints and Team ID, SDK warnings, and `next_steps`. An Android app with test keys but no release key warns (live links won't open it); with neither it fails.
  - On the test host (`mode: test`) the `missing_fingerprints` and `wrong_fingerprint` fixes name the test keys and `doctor --fix`; on live hosts they name the Play App Signing key.
- **Team testing** (signed in; compares this computer's build with Clikgate; edit the fields under Connect › Apps › your app › Test builds):
  - `clikgate.android.test_signing_key`: this computer's debug key (keytool) is in the test keys (pass), is in the live list ("Your debug key is published on your live domains; it belongs in the test keys", warn), or is missing (fail). Skipped when keytool or the keystore isn't found.
  - `clikgate.<platform>.test_identifiers`: a debug app ID that differs from release and isn't in the test build IDs fails.
  - `clikgate.<platform>.test_build_url`: no test build link warns ("teammates without the app go to the store; add a test build link").
  - `--fix` signs in without asking and adds only what is safe: this computer's debug key to the test keys and the debug app IDs to the test build IDs (`PATCH /v1/apps/{id}`). It never removes anything, prints what it changed ("Changed in Clikgate (--fix adds only, never removes):"), then runs the checks. Not with `--json`.
- **Platform verdicts** (signed in; a network error is a skip with the reason, never a failure):
  - `google.assetlinks.<host>`: Google's Digital Asset Links API (`assetlinks:check`, no API key) for each host whose assetlinks.json Clikgate found correct: the live keys and the package name on live hosts; the test keys on the test host, for this computer's debug app ID when it has its own. Pass when Google answers `linked: true`; fail when it says no for every key; warn when only some keys are linked. Right after `--fix` changed the test keys or IDs, the test host is skipped (Google re-reads the file within minutes).
  - `apple.cdn.<host>` (iOS, live hosts): App Store and TestFlight installs read `https://app-site-association.cdn-apple.com/a/v1/<host>`. Pass when it lists `<TEAMID>.<bundle ID>`; warn "Apple's copy … is out of date" when Clikgate's file lists the app but the CDN doesn't (or answers 404). Debug builds read the origin file.
  - `android.play_app_signing`: when the release signing keystore is readable (`signingConfigs` with literals, `key.properties`, Gradle properties such as `MYAPP_UPLOAD_*`, or `System.getenv`; keytool gets the password through its environment, never on the command line, and it is never printed), its SHA-256 is compared with the live keys. Only that key registered warns that the Play app signing key is probably missing; release builds signed with the debug key warn; not readable is an optional skip that says to confirm the Play key is registered.
- **Live test:** it waits up to 5 minutes for the first test-mode SDK request: "Clikgate is receiving events from <platform> ✓".
- **Readiness certificate:** each check is tagged with the cells it affects: `live-release`, `test-debug`, `test-release`, `live-debug` (live = the app's live hosts, test = its test host; release = release-signed builds including Play, App Store, TestFlight and shared release builds, debug = debug builds). A cell is Ready (its checks pass), Ready with warnings, Not ready (a check fails, or a warning marked `blocking` stops links from opening those builds; the failing titles are listed), Not checked (a needed check was skipped, e.g. not signed in: it never certifies without Clikgate's side), or Not used. `live-debug` is not used unless debug builds really open live links (Android: a debug key is in the live keys and the debug build has no app ID of its own; iOS: a Debug configuration lists a live host with the release bundle ID). `test-release` is not used unless a release build declares the test host (which fails anyway). The human output ends with a table (one column per platform for Flutter, React Native and Expo), one headline ("Certified: ready for live links in release builds and test links in debug builds." only when every used cell is Ready) and "What's left", the open problems grouped by the cell they unblock.
- **Resolutions:** every failing, warning or skipped check carries numbered steps (dashboard paths such as Connect › Apps › your app › Identifiers and store links, Connect › Branded domains, Developers › SDKs; Play Console and Apple Developer paths; and how to confirm, e.g. `adb shell pm get-app-links <package>` or re-running doctor). In JSON: `steps`, `fixable` and `fix_command` per check.
- **Fixing:** `--fix` (or, in a terminal, "Fix these N problems now?", listed first, default yes) applies:
  - project files, with the setup command's editors: Android App Links (live hosts with `autoVerify` in the main manifest, the test host in `src/debug`), backup rules, iOS Associated Domains per configuration (live hosts in Release, the test host in Debug, `CODE_SIGN_ENTITLEMENTS` links). Diffs are printed; outside git the files are backed up first. Removing a test host or `?mode=developer` from release entitlements is asked separately ("Remove …?"; `--yes` allows it without asking). A test host in a release Android manifest is left to the steps;
  - Clikgate (adds only): this computer's debug key and debug app IDs (test builds), the local release key (live keys), the Team ID from the Xcode project, and the Play app signing key: pasted when asked in a terminal (validated) or given with `--play-signing-sha256 <SHA-256>`;
  - then it checks again and prints the table after fixing ("After fixing:").
- **`--require <cells>`** (comma list, or `all`): exit 1 unless those cells are Ready; Ready with warnings counts unless `--strict`. The exit code then depends only on those cells. Without Clikgate's side the cells are Not checked, so CI passes an API key (below).
- **API key (CI):** `CLIKGATE_API_KEY` (preferred) or `--api-key <cg_live_…|cg_test_…>` replaces the browser sign-in, also with `--json` and outside a terminal. It is used for `GET /v1/apps`, `GET /v1/cli/setup-check` and, through them, the Google and Apple verdicts. Both endpoints take the read-only `apps:read` scope (dashboard label "View apps"), which can't change anything; `apps:manage` ("Manage apps and SDK keys") also works. `PATCH /v1/apps/{id}` needs `apps:manage`, so only a key with it can be used by `--fix`; a read-only key with `--fix` checks and prints which scope the change needs. Create one under Developers › API keys & clients › Create API key › Scopes › View apps (live or test mode both work). The key is never printed: output shows `cg_live_abcd…`. SDK keys (`cg_sdk_…`) and setup sign-in tokens (`cg_cli_…`) are refused with that path. A key Clikgate refuses (401) or that lacks the scope (403) becomes the failing check `clikgate.api_key` (all cells Not ready) with the steps. `--fix` with a key outside a terminal updates Clikgate only; project files need a terminal or `--yes`. `--fix` still doesn't combine with `--json`.

```yaml
# .github/workflows/deep-links.yml
name: Deep links
on: [push]
jobs:
  doctor:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-node@v4
        with:
          node-version: 22
      - name: Clikgate readiness
        env:
          CLIKGATE_API_KEY: ${{ secrets.CLIKGATE_API_KEY }}
        run: npx @clikgate/setup doctor --json --no-wait --require live-release,test-debug > doctor.json
      - if: always()
        run: jq -r '.readiness.headline, (.readiness.cells[] | "\(.cell): \(.status) \(.failing | join("; "))")' doctor.json
```
- `--json` prints one document to stdout, with human text on stderr. It never opens a browser to sign in and never fixes: without an API key (`CLIKGATE_API_KEY` or `--api-key`) it runs local checks only; with one it checks Clikgate too. Schema: `cli/schema/doctor-report.schema.json` (`schema_version: 1`, shipped in the npm package). Additive fields: `readiness` (`certified`, `headline`, `cells[]` with `cell`, `links`, `build`, `status`, `platforms`, `failing`, `not_checked`, `warnings`, `note`) and, per check, `platform`, `cells`, `blocking`, `optional`, `fixable`, `fix_command`, `steps`. The exit code is 0 when `ok`, else 1 (with `--require`: the required cells).

## Offline mode

`npx @clikgate/setup --sdk-key cg_sdk_test_… --domain yourapp.ciz.to,go.acme.com` configures the project without signing in: no app creation, no fingerprints sent, no server checks. The debug host is derived from the app subdomain (`yourapp.ciz.to` or, on Free, `yourapp.ciz.ng` → `yourapp.dev.ciz.to`) and added to debug builds; test hosts given in `--domain` are moved to debug builds.

- A live key is refused: "Use the test key; switch to live for release builds." (exit 1).
- A shared domain in `--domain` is refused (exit 1): "ciz.to: remove this: shared domains can't open your app. Pass your app's link subdomain instead…".
- Without an app subdomain in `--domain`, debug builds get no test host and a manual step says so.
- Signing details become a manual step.

## Undoing

- In a git repository: `git checkout -- <files>` and delete the new files the summary lists.
- Outside git: copy the files back from `.clikgate-setup-backup/<timestamp>/` (its `README.txt` lists new files to delete).
- The marked blocks (`clikgate-setup:start` … `end`) are what the SDK removal guide looks for.

## Versions it writes (kept in step with the SDKs)

`cli/src/constants.ts` (`SDK`) holds the package names, versions and constraints the command writes and doctor's `sdk.version` minimums. They must equal the SDKs in this repository:

| `SDK.*` | Must equal |
|---|---|
| `android` `group` / `artifact` / `version` | `android/gradle.properties` `GROUP` / `POM_ARTIFACT_ID` / `VERSION_NAME` |
| `ios` `pod` / `version` / `podConstraint` (`~> major.minor`) | `ios/Clikgate.podspec` `s.name` / `s.version` |
| `flutter` `package` / `minimum` / `constraint` (`^version`) | `flutter/pubspec.yaml` `name` / `version` |
| `reactNative` `package` / `minimum` / `constraint` (`^version`) | `react-native/package.json` `name` / `version` |

`ENGAGE` holds the same fields for the Clikgate Engage add-on (in-app messages): `clikgate_engage`,
`@clikgate/react-native-engage`, `com.clikgate:clikgate-engage`, `ClikgateEngage` (the Swift package product, Swift
module `ClikgateMessages`; `pod` names the native add-on's podspec, which the command doesn't write into Podfiles). The check finds each Engage package's manifest among the tracked files by its
name (a `pubspec.yaml`, `package.json`, podspec or `gradle.properties` with that name) and compares it the same
way. Until a package is in this repository it is reported as not checked. The versions are 1.0.0, the planned
first release: set them to the real versions when the Engage packages are released.

`node scripts/check_cli_sdk_versions.mjs` (or `cd cli && npm run check:sdk-versions`) fails when they drift; it also checks `CLI_VERSION` against `cli/package.json` and against the Flutter runner's `setup_binaries.g.dart` (version, and the checksums when the binaries are built). CI runs it (`cli.yml` › `sdk-versions`, and before every `cli-release.yml` publish). So an SDK release that bumps a version bumps `cli/src/constants.ts`, the CLI's snapshots (`cd cli && npm run test:update`, then review), this page, and the CLI changelog in the same change. The AI guides in [clikgate/clikgate-sdks](https://github.com/clikgate/clikgate-sdks) (`ai-guides/versions.json`) are checked against the same constants there.

## Tests and CI

- `cd cli && npm ci && npm test`. This runs vitest:
  - snapshot diffs of every fixture, and a second run that changes nothing;
  - the app's test subdomain (`acme.dev.ciz.to`) only in debug manifests and Debug entitlements, and no shared domain anywhere;
  - edits on unrecognised shapes become manual steps;
  - the dirty-tree prompt, backups, and undo after a failed write or a failed install;
  - the device flow against a mock server, including RFC-style 400 errors;
  - a signed-in run (app creation, fingerprints, app subdomains from `app_link_domains`, per-platform keys), confirming an unconfirmed subdomain (availability check, another name, `--yes`, skipping);
  - offline refusals (a live key, a shared domain in `--domain`);
  - every doctor failure type, validated against the JSON schema.
- `.github/workflows/cli.yml` runs on changes to `cli/` and to the SDK sources the command depends on (the version files above, and the configure APIs and Expo plugin its snippets call):
  - the SDK version check (`scripts/check_cli_sdk_versions.mjs`);
  - unit tests;
  - a Node 18 smoke run over all fixtures;
  - **iOS project-file validation on Linux** (`scripts/validate-ios.mjs` plus `swiftc -parse`);
  - **end-to-end jobs** from fresh `flutter create`, React Native CLI and `create-expo-app` (blank and router) projects, plus the Android Studio fixtures. Each job runs `setup --sdk-key … --domain … --yes`, checks that a second run changes nothing, builds Android debug **and release** against the SDKs built from this checkout (Android to Maven local, Flutter by path, React Native by `--install-links`), checks the merged manifests (`scripts/check-merged-manifests.sh`), and runs `doctor --json`.
  - iOS is never built in CI.
- `.github/workflows/cli-release.yml`: publishes to npm with trusted publishing and provenance on a `cli-v<version>` tag.

## Fixtures (`cli/test/fixtures/`)

| Fixture | Made with |
|---|---|
| `flutter` | `flutter create --org com.example --platforms android,ios` (Flutter 3.41.8) |
| `react-native` | `npx @react-native-community/cli@20.2.0 init RnApp` (React Native 0.88.0) |
| `expo-blank` | `npx create-expo-app@5.0.0 --template blank-typescript` (Expo SDK 58) |
| `expo-router` | `npx create-expo-app@5.0.0` (default Expo Router template, SDK 58) |
| `expo-native` | `expo-blank` + `npx expo prebuild` (real `android/` and `ios/`) |
| `android-compose` | hand-made from Android Studio 2025.2's "Empty Activity" template sources (Kotlin DSL, version catalog) |
| `android-views` | hand-made from Android Studio 2025.2's "Empty Views Activity" template sources (Groovy DSL, two product flavours) |
| `ios-swiftui` | hand-made from Xcode 26.3's iOS App template, SwiftUI (objectVersion 77, synchronized folders); checked with `xcodebuild -list` |
| `ios-uikit` | hand-made from Xcode 26.3's iOS App template, Storyboard/UIKit, with a Podfile; checked with `xcodebuild -list` |
| `monorepo` | hand-made pnpm workspace whose `apps/mobile` is a copy of `react-native` |

Fixtures are trimmed to the files the command reads or edits: no build outputs, `node_modules`, images or Gradle wrappers. The two Android Studio fixtures keep the template's resources (themes, strings, launcher icons, `backup_rules.xml`, `data_extraction_rules.xml`) because CI builds them.

## Publishing

`.github/workflows/cli-release.yml` publishes `@clikgate/setup` to npm with trusted publishing and provenance (GitHub
environment `npm`). To release: bump `cli/package.json` `version` and `CLI_VERSION` in `cli/src/constants.ts`, update
the changelog, run `node scripts/check_cli_sdk_versions.mjs`, then tag `cli-v<version>` and push the tag. Release the
SDK versions the command writes first, so `npx @clikgate/setup` never installs an unpublished version.
