# @clikgate/setup

Set up [Clikgate](https://clikgate.com) in your app project with one command: Flutter, React Native, Expo, Android or iOS.

```sh
npx @clikgate/setup          # set up (shows every change and asks first)
npx @clikgate/setup doctor   # check a setup and certify it; --fix fixes what it safely can
npx @clikgate/setup website  # a website: the web script and, with your own server, the /cg/keep route
npx @clikgate/setup signing  # in-app message signing keys: init --vault, revoke, dev, check
```

What it does:
- detects the project;
- signs in through your browser;
- picks or creates your Clikgate app;
- adds the SDK and the start-up code;
- configures app links: your app's link subdomain (`yourapp.ciz.to`) and custom domains in every build, the test subdomain `yourapp.dev.ciz.to` in **debug builds only**, never a shared domain (`ciz.to`, `ciz.ng`, `dev.ciz.to`);
- sends your app's signing details to Clikgate: your debug signing key goes to the app's **test keys** (listed only on `yourapp.dev.ciz.to`), the Play App Signing key to the live keys;
- prepares team testing: a debug build with its own app ID (`applicationIdSuffix ".debug"`, or a different Debug bundle ID) is added to the app's test build IDs, and it asks where teammates get your test build;
- asks "Do you want in-app messages?" and only on yes adds the Clikgate Engage package next to the Clikgate SDK (`clikgate_engage`, `@clikgate/react-native-engage`, `com.clikgate:clikgate-engage`, or on iOS the step to add the `ClikgateEngage` Swift package product), with the step for your signing keys (`--in-app-messages` / `--no-in-app-messages` answer without asking);
- checks that events arrive.

Every file change is shown as a diff before anything is written. It uses only your **test** SDK key and never handles live keys.

- `--dry-run` shows the plan and the diffs and changes nothing.
- `--yes` applies without asking (the diffs are still printed).
- Offline, without signing in (for AI assistants and CI): `npx @clikgate/setup --sdk-key cg_sdk_test_… --domain yourapp.ciz.to,go.yourbrand.com`.
- `--test-build-url <https link>` saves where teammates get your test build (a TestFlight public link, Firebase App Distribution or Play internal app sharing). Test links opened without the app go there instead of the store. Use `android=<link>,ios=<link>` for a different link per platform.
- `doctor --json` prints a machine-readable report (schema: `schema/doctor-report.schema.json`), with the readiness certificate in `readiness` and `steps`, `fixable` and `fix_command` per check.
- `doctor --require live-release,test-debug` exits 1 unless those readiness cells are ready (`all` for every cell; `--strict` also refuses warnings).
- In CI, give doctor a secret API key instead of signing in: `CLIKGATE_API_KEY` (or `--api-key`). It needs the read-only `apps:read` scope: create it under **Developers › API keys & clients › Create API key**, with **View apps** ticked. That key can't change anything. Only if CI also runs `--fix`, tick **Manage apps and SDK keys** (`apps:manage`) instead. The key is never printed. With a key, `--fix` outside a terminal updates Clikgate only; project files need a terminal or `--yes`.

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

**Readiness certificate.** `doctor` ends with one verdict on whether Clikgate and deep links are good to go, for live links (your link subdomain and custom domains) and test links (`yourapp.dev.ciz.to`), in release builds (Play, App Store, TestFlight) and debug builds. Signed in, it also asks the platforms themselves: Google's Digital Asset Links API for each Android host, and Apple's CDN copy of the file that App Store and TestFlight installs read. It compares your release signing key with the keys in Clikgate, so a missing Play app signing key is caught before Play installs open the browser. It never certifies without checking Clikgate's side, so sign in when it asks.

```
Readiness
  live·release  Ready
  test·debug    Ready
  test·release  Not used: release builds open live links
  live·debug    Not used: debug builds open test links
Certified: ready for live links in release builds and test links in debug builds.
```

Each problem comes with numbered steps (where to click, what to copy where, and how to confirm it worked). `doctor --fix`, or answering yes to "Fix these problems now?", fixes what it safely can: app links in your manifests and entitlements (it asks before removing anything), and your debug key, release key, debug app IDs and Team ID in Clikgate. Paste the Play app signing key when asked, or pass `--play-signing-sha256 <SHA-256>`. Then it checks again and prints the table.

Testing with your team: when you sign in, `doctor` compares this computer's build with Clikgate. It checks that your debug signing key is in the app's test keys (it warns when the key is on your live domains instead), that a debug build with its own app ID is in the test build IDs, and that a test build link is set. `doctor --fix` adds this computer's debug key and debug app ID to Clikgate and prints what it changed. In Clikgate it only adds, never removes. You can edit all of these in the dashboard under **Connect › Apps › your app › Test builds**.

```
  ✗ Android: this computer's debug key isn't in Clikgate  (AA:BB:CC…88:99)
      Test links won't open debug builds signed on this computer. Run `npx @clikgate/setup doctor --fix` or `npx @clikgate/setup`, or add it in Connect › Apps › your app › Test builds › Test signing keys (SHA-256).
      1. Run `npx @clikgate/setup doctor --fix` (adds this computer's debug key and debug app ID), or add them in Connect › Apps › your app › Test builds › Test signing keys (SHA-256).
      2. Run `npx @clikgate/setup doctor` again in a few minutes.
  ! Android: teammates without the app go to the store; add a test build link
```

Websites: `website` finds the Clikgate script tag (or adds it to your layout) and detects your server from its package files (Next.js, Express, Laravel, Django, Spring Boot, ASP.NET Core, Go); when it can't tell, it asks "Does your website have its own server?". With a server it adds the `/cg/keep` route and `data-server-endpoint="/cg/keep"`. For a Go server (`go.mod`) it changes no files: it prints the `go get` line and the keep handler to mount, and the script tag to add. Safari, and every browser on iPhone, keeps a click ID saved by a script for up to 7 days (sometimes less). When your server saves it, it lasts as long as you choose, up to the browser's limit. WordPress and Shopify need no route: the Clikgate plugin and app keep the click ID themselves. `--website-server <nextjs|express|laravel|django|spring-boot|aspnet-core|go|wordpress|shopify|none>` skips detection and the question; `--web-key cgw_test_…` sets the key for a new tag.

Message signing: your own server signs every in-app message, so only messages you signed can appear in your app.
- `signing init --vault gcp|aws|azure --signer <identity>` creates a main, a backup and a test key in your own key vault (Google Cloud KMS, AWS KMS, Azure Key Vault) with your cloud login (`gcloud`, `aws` or `az`): never exportable, with deletion protection, the backup in another project, account or vault (`--backup-project`, `--backup-profile`, `--backup-vault-name`). Your signing servers' identity may sign with the main and test keys, nothing else. It writes `clikgate-signing.yaml` with key references and public keys only, prints the public keys and the app line, and sends nothing to Clikgate. `--dry-run` shows the plan.
- `signing revoke --key live` stops trusting a lost or exposed main key: a notice signed with your backup key (`CLIKGATE_SIGNING_BACKUP_KEY`, or the key vault reference in the settings file), sent with your live server API key after you type the key ID. `--print-only` sends nothing.
- `signing dev` is a test signer on your own computer: a test server API key and your test key only.
- `signing check` loads your keys and rules as your server SDK would.
- No command creates secret keys: create them in **Settings › In-app messages › Signing › Create signing keys**.

Go server projects: in a folder with a `go.mod` and no app project, setup and `doctor` say they found a Go server project and print the Clikgate Go SDK's install (`go get github.com/clikgate/clikgate-go`, Go 1.22 or later), the quick start and the docs link (https://clikgate.com/docs/sdks/go). They change nothing in a Go project. The Go SDK reads its server API key (`cg_live_…` or `cg_test_…`) from the `CLIKGATE_API_KEY` environment variable, on your server only. In a monorepo with an app and a Go server, the app is set up as usual and a one-line note points to the Go SDK.

Exit codes: 0 success, 1 problems found or a step failed, 2 cancelled, 3 sign-in failed.

Node.js 18 or newer. No telemetry. Signed in, `doctor` also asks Google's Digital Asset Links API and Apple's CDN about your link hosts (host names, package name, bundle ID and public signing fingerprints only). MIT licence. Docs: https://clikgate.com/docs/setup-command
