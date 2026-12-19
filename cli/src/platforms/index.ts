import * as path from 'node:path';
import type { Platform } from '../args';
import { ENGAGE, SDK, SIGNING_KEYGEN_PATH, signingKeysSnippets } from '../constants';
import { setupSubcommand } from '../command';
import type { PackageManager } from '../detect';
import { addExpoPlugin, addPackageDependency, findClikgatePlugin, parseJsonc, setExpoValueIfMissing } from '../edit/json';
import { setApplicationName, applicationName } from '../edit/androidManifest';
import { addCatalogEntries, addDependency as addGradleDependency, catalogAliasFor, dependencyLine, hasClikgateDependency } from '../edit/gradle';
import { addDependency as addPubDependency, dependencyConstraint } from '../edit/pubspec';
import {
  editDartMain,
  editJsRoot,
  editObjcPushForward,
  editSwiftPushForward,
  editKotlinActivity,
  editKotlinApplication,
  editSwiftUIApp,
  editUIKitAppDelegate,
  editUIKitSceneDelegate,
  jsConfigureLines,
  newKotlinApplication,
  pushForwardSnippet,
  type PushForwardTarget,
  type SourceResult,
  type StartupConfig,
} from '../edit/source';
import { exists, read, rel } from '../fsutil';
import { PlanBuilder, type Plan } from '../plan';
import { findClassFile, type AndroidModule } from '../project/android';
import { targetSwiftFiles, type IosProject } from '../project/ios';
import { planAndroidBackup, planAndroidLinks, planIosLinks, planIosPushEntitlements, planUriScheme, type LinkDomains } from './native';
import { which } from '../which';
import { versionAtLeast } from '../doctor';

/** An existing, older constraint is never rewritten: it becomes a manual step. */
function outdated(pb: PlanBuilder, name: string, current: string, wanted: string, minimum: string, file: string): void {
  if (versionAtLeast(current, minimum) === false) {
    pb.manual(`Update ${name}`, `${file} has ${name} ${current}; this setup needs ${minimum} or newer. Change it to ${wanted} and reinstall.`);
  }
}

export interface PlanContext {
  root: string;
  platform: Platform;
  startup: StartupConfig;
  links: LinkDomains;
  android?: AndroidModule;
  ios?: IosProject;
  packageManager: PackageManager;
  /** Expo: the app config file (app.json, or app.config.js/ts which is never edited). */
  appConfig?: string;
  /** Expo: identifiers to write into app.json when missing (asked during app matching). */
  expoIds?: { androidPackage?: string; iosBundleId?: string };
  install: boolean;
  /** The app's URI scheme for "Open in app" (written to Info.plist / AndroidManifest / app.json), and the URL name. */
  uriScheme?: { scheme: string; urlName: string };
  /** In-app messages: add the Clikgate Engage package next to the Clikgate SDK. */
  engage?: boolean;
}

function source(pb: PlanBuilder, file: string, result: SourceResult, summary: string, doneLabel: string): void {
  if (result.kind === 'done') pb.done(doneLabel);
  else if (result.kind === 'change') pb.change(file, result.text, summary);
  else pb.manual(doneLabel.replace(/^[^:]+: /, ''), result.reason, result.snippet);
}

function installCommand(pm: PackageManager): string[] {
  return [pm, 'install'];
}

function addJsDependency(pb: PlanBuilder): void {
  const pkg = pb.current('package.json');
  if (pkg === null) return;
  const deps = parseJsonc<{ dependencies?: Record<string, string> }>(pkg).dependencies ?? {};
  if (deps[SDK.reactNative.package]) {
    pb.done(`${SDK.reactNative.package} dependency`);
    outdated(pb, SDK.reactNative.package, deps[SDK.reactNative.package], SDK.reactNative.constraint, SDK.reactNative.minimum, 'package.json');
    return;
  }
  pb.change('package.json', addPackageDependency(pkg, SDK.reactNative.package, SDK.reactNative.constraint), `add ${SDK.reactNative.package} ${SDK.reactNative.constraint}`);
}

function podInstall(pb: PlanBuilder, ios: IosProject | undefined, ctx: PlanContext): void {
  if (!ctx.install || !ios?.podfile) return;
  if (!which('pod')) {
    pb.reminder(`Run \`pod install\` in ${rel(ctx.root, ios.srcRoot) || '.'} on a Mac before building for iOS.`);
    return;
  }
  const useBundler = exists(path.join(ctx.root, 'Gemfile')) && which('bundle');
  pb.command('iOS pods', useBundler ? ['bundle', 'exec', 'pod', 'install'] : ['pod', 'install'], ios.srcRoot, 'Run pod install now?');
}

/** RN bare / Expo with ios/: Clikgate's module picks links up from RCTLinkingManager. */
function rnIosForwarding(pb: PlanBuilder, ios: IosProject): void {
  const files = targetSwiftFiles(ios).concat(
    ['AppDelegate.mm', 'AppDelegate.m'].map((n) => path.join(ios.srcRoot, ios.target, n)).filter(exists)
  );
  // Expo's AppDelegate / scene delegate forward links to RCTLinkingManager themselves.
  const forwards = files.some((f) => /RCTLinkingManager|ExpoAppDelegate|ExpoAppSceneDelegate/.test(read(f)));
  if (forwards) pb.done('iOS: links reach Clikgate through RCTLinkingManager');
  else {
    pb.manual(
      'iOS link forwarding',
      "Your AppDelegate/SceneDelegate doesn't forward links to RCTLinkingManager. Add the two methods below (or forward with ClikgateRN.handle(url:) / ClikgateRN.continue(userActivity:)).",
      [
        'func application(_ app: UIApplication, open url: URL, options: [UIApplication.OpenURLOptionsKey: Any] = [:]) -> Bool {',
        '  RCTLinkingManager.application(app, open: url, options: options)',
        '}',
        'func application(_ application: UIApplication, continue userActivity: NSUserActivity,',
        '                 restorationHandler: @escaping ([UIUserActivityRestoring]?) -> Void) -> Bool {',
        '  RCTLinkingManager.application(application, continue: userActivity, restorationHandler: restorationHandler)',
        '}',
      ].join('\n')
    );
  }
}

function uriScheme(pb: PlanBuilder, ctx: PlanContext): void {
  if (ctx.uriScheme) planUriScheme(pb, { android: ctx.android, ios: ctx.ios }, ctx.uriScheme.scheme, ctx.uriScheme.urlName);
}

function nativeLinks(pb: PlanBuilder, ctx: PlanContext, flutter: boolean): void {
  const hasAny = ctx.links.live.length > 0 || Boolean(ctx.links.test);
  if (ctx.android && hasAny) planAndroidLinks(pb, ctx.android, ctx.links, { flutter });
  else if (ctx.android && flutter) planAndroidLinks(pb, ctx.android, ctx.links, { flutter });
  if (ctx.android) planAndroidBackup(pb, ctx.android);
  if (ctx.ios && hasAny) planIosLinks(pb, ctx.ios, ctx.links, { flutter });
  else if (ctx.ios) planIosPushEntitlements(pb, ctx.ios);
}

/** Objective-C AppDelegates of the app target (React Native before 0.77, older Expo, ObjC apps). */
function objcAppDelegates(ios: IosProject): string[] {
  return ['AppDelegate.mm', 'AppDelegate.m'].map((n) => path.join(ios.srcRoot, ios.target, n)).filter(exists);
}

/**
 * The one line that hands the APNs token to Clikgate (`automaticPushToken` registers for remote
 * notifications; the token arrives in the AppDelegate). Added to a UIKit AppDelegate (Swift or
 * Objective-C) when missing; Flutter needs nothing (the plugin is an application delegate).
 */
function planIosPushForward(pb: PlanBuilder, ios: IosProject, target: PushForwardTarget, swiftUIApp = false): void {
  const swift = targetSwiftFiles(ios).find((f) => /class\s+\w+\s*:[^{]*\b(UIApplicationDelegate|ExpoAppDelegate|RCTAppDelegate)\b/.test(read(f)));
  const file = swift ?? objcAppDelegates(ios)[0];
  const doneLabel = 'iOS: APNs token forwarded to Clikgate (uninstall tracking)';
  if (!file) {
    pb.manual(
      'Forward the APNs token',
      swiftUIApp
        ? 'Uninstall tracking: your SwiftUI app has no AppDelegate. Add one with @UIApplicationDelegateAdaptor and forward the APNs token (the SDK registers for it itself; users are never asked for notification permission).'
        : `Uninstall tracking: no AppDelegate found in ${ios.target}/. Forward the APNs token in application(_:didRegisterForRemoteNotificationsWithDeviceToken:).`,
      pushForwardSnippet('swift', target, swiftUIApp)
    );
    return;
  }
  const r = rel(pb.root, file);
  const header = path.join(path.dirname(file), 'AppDelegate.h');
  const result = file.endsWith('.swift')
    ? editSwiftPushForward(pb.current(r)!, target, r)
    : editObjcPushForward(pb.current(r)!, target, r, exists(header) ? read(header) : '');
  source(pb, r, result, 'forward the APNs token to Clikgate (uninstall tracking)', doneLabel);
}

// ------------------------------------------------------------------------------------ Flutter

function planFlutter(pb: PlanBuilder, ctx: PlanContext): void {
  const pubspec = pb.current('pubspec.yaml')!;
  const existing = dependencyConstraint(pubspec, SDK.flutter.package);
  if (existing) {
    pb.done(`${SDK.flutter.package} dependency`);
    outdated(pb, SDK.flutter.package, existing, SDK.flutter.constraint, SDK.flutter.minimum, 'pubspec.yaml');
  } else pb.change('pubspec.yaml', addPubDependency(pubspec, SDK.flutter.package, SDK.flutter.constraint), `add ${SDK.flutter.package} ${SDK.flutter.constraint}`);
  planEngage(pb, ctx);
  nativeLinks(pb, ctx, true);
  uriScheme(pb, ctx);
  const mainRel = 'lib/main.dart';
  const main = pb.current(mainRel);
  if (main === null) pb.manual('Start Clikgate', 'lib/main.dart not found. Call Clikgate.configure before runApp.', editDartMain('void main() {\n  runApp(const MyApp());\n}\n', ctx.startup).kind === 'change' ? undefined : undefined);
  else source(pb, mainRel, editDartMain(main, ctx.startup), 'start Clikgate', 'Flutter: start-up code in lib/main.dart');
  if (ctx.install) {
    if (which('flutter')) pb.command('Flutter packages', ['flutter', 'pub', 'get'], ctx.root);
    else pb.reminder('Run `flutter pub get` (Flutter wasn\'t found on PATH).');
  }
  pb.reminder('Listen to deep links in your root widget: `Clikgate.onDeepLink.listen((link) => …)` (links that arrive before you listen are replayed).');
}

// ------------------------------------------------------------------------------- React Native

function jsRootFile(root: string, candidates: string[]): string | undefined {
  return candidates.find((c) => exists(path.join(root, c)));
}

function planReactNative(pb: PlanBuilder, ctx: PlanContext): void {
  addJsDependency(pb);
  planEngage(pb, ctx);
  nativeLinks(pb, ctx, false);
  uriScheme(pb, ctx);
  if (ctx.ios) rnIosForwarding(pb, ctx.ios);
  if (ctx.ios) planIosPushForward(pb, ctx.ios, 'react-native');
  const file = jsRootFile(ctx.root, ['App.tsx', 'App.jsx', 'App.js', 'src/App.tsx', 'src/App.js']);
  if (!file) pb.manual('Start Clikgate', 'No App.tsx / App.js found. Call Clikgate.configure once at start-up and subscribe to onDeepLink in your root component.', jsConfigureLines(ctx.startup).join('\n'));
  else source(pb, file, editJsRoot(pb.current(file)!, ctx.startup, file), 'start Clikgate', `React Native: start-up code in ${file}`);
  if (ctx.install) pb.command('JavaScript packages', installCommand(ctx.packageManager), ctx.root);
  podInstall(pb, ctx.ios, ctx);
}

// --------------------------------------------------------------------------------------- Expo

function planExpo(pb: PlanBuilder, ctx: PlanContext): void {
  addJsDependency(pb);
  planEngage(pb, ctx);
  const cfgRel = ctx.appConfig ? rel(ctx.root, ctx.appConfig) : 'app.json';
  const pluginProps = { linkDomains: ctx.links.live, testLinkDomain: ctx.links.test };
  if (cfgRel === 'app.json') {
    let text = pb.current('app.json')!;
    const before = text;
    const found = findClikgatePlugin(parseJsonc(text));
    text = addExpoPlugin(text, pluginProps);
    if (ctx.expoIds?.androidPackage) text = setExpoValueIfMissing(text, ['android', 'package'], ctx.expoIds.androidPackage);
    if (ctx.expoIds?.iosBundleId) text = setExpoValueIfMissing(text, ['ios', 'bundleIdentifier'], ctx.expoIds.iosBundleId);
    // Expo writes `scheme` into Info.plist and AndroidManifest on prebuild
    if (ctx.uriScheme) text = setExpoValueIfMissing(text, ['scheme'], ctx.uriScheme.scheme);
    if (text !== before) pb.change('app.json', text, found ? 'complete the Clikgate config plugin' : `Clikgate config plugin: ${pluginProps.linkDomains.join(', ')}${pluginProps.testLinkDomain ? `; ${pluginProps.testLinkDomain} in development/preview builds only` : ''}`);
    else pb.done('Expo: Clikgate config plugin in app.json');
  } else {
    pb.manual(
      'Expo config plugin',
      `${cfgRel} is code, so the setup command doesn't edit it. Add this entry to its \`plugins\` array:`,
      JSON.stringify([SDK.reactNative.package, pluginProps], null, 2)
    );
  }
  if (ctx.android || ctx.ios) nativeLinks(pb, ctx, false);
  uriScheme(pb, ctx);
  if (ctx.ios) rnIosForwarding(pb, ctx.ios);
  // ios/ checked in: edit it like bare React Native (the config plugin does the same on prebuild).
  if (ctx.ios) planIosPushForward(pb, ctx.ios, 'react-native');
  const pkg = parseJsonc<{ main?: string }>(pb.current('package.json') ?? '{}');
  const router = pkg.main === 'expo-router/entry';
  const file = router
    ? jsRootFile(ctx.root, ['src/app/_layout.tsx', 'app/_layout.tsx', 'src/app/_layout.jsx', 'app/_layout.jsx', 'src/app/_layout.js', 'app/_layout.js'])
    : jsRootFile(ctx.root, ['App.tsx', 'App.jsx', 'App.js', 'src/App.tsx', 'src/App.js']);
  if (!file) pb.manual('Start Clikgate', router ? 'No app/_layout file found.' : 'No App.tsx / App.js found.', jsConfigureLines(ctx.startup).join('\n'));
  else source(pb, file, editJsRoot(pb.current(file)!, ctx.startup, file), 'start Clikgate', `Expo: start-up code in ${file}`);
  if (ctx.install) pb.command('JavaScript packages', installCommand(ctx.packageManager), ctx.root);
  pb.reminder('Expo: build a new development build (`npx expo run:android` / `npx expo run:ios`, or `eas build --profile development`). Expo Go and old builds don\'t include the Clikgate native module or the new app links.');
  podInstall(pb, ctx.ios, ctx);
}

// ------------------------------------------------------------------------------ Native Android

function planAndroid(pb: PlanBuilder, ctx: PlanContext): void {
  const mod = ctx.android!;
  const buildRel = rel(ctx.root, mod.buildFile);
  const build = pb.current(buildRel)!;
  const catalogRel = mod.catalog ? rel(ctx.root, mod.catalog) : undefined;
  const catalog = catalogRel ? pb.current(catalogRel)! : undefined;
  if (hasClikgateDependency(build, catalog)) pb.done(`${SDK.android.group}:${SDK.android.artifact} dependency`);
  else if (catalogRel && catalog) {
    const alias = catalogAliasFor(catalog);
    pb.change(catalogRel, addCatalogEntries(catalog), `add ${SDK.android.artifact} ${SDK.android.version} to the version catalog`);
    const line = alias ? dependencyLine(mod.kotlinDsl, true).replace('clikgate.android', alias.replace(/[-_]/g, '.')) : dependencyLine(mod.kotlinDsl, true);
    pb.change(buildRel, addGradleDependency(build, line), `add ${SDK.android.artifact}`);
  } else {
    pb.change(buildRel, addGradleDependency(build, dependencyLine(mod.kotlinDsl, false)), `add ${SDK.android.group}:${SDK.android.artifact}:${SDK.android.version}`);
  }
  planEngage(pb, ctx);
  nativeLinks(pb, ctx, false);
  uriScheme(pb, ctx);

  // Application class: extend it, or create ClikgateApplication.kt and register it.
  const manifestRel = rel(ctx.root, mod.mainManifest);
  const appName = applicationName(pb.current(manifestRel)!);
  const pkg = mod.namespace ?? mod.applicationIds[0];
  if (appName && !appName.startsWith('${')) {
    const file = findClassFile(mod.moduleDir, pkg, appName);
    if (file && file.endsWith('.kt')) {
      const r = rel(ctx.root, file);
      source(pb, r, editKotlinApplication(pb.current(r)!, ctx.startup, r), 'start Clikgate in Application.onCreate', `Android: start-up code in ${r}`);
    } else {
      pb.manual('Start Clikgate', `Add Clikgate.configure to ${appName}.onCreate()${file ? ` (${rel(ctx.root, file)} is Java)` : ''}.`, editKotlinApplication('', ctx.startup, appName).kind === 'manual' ? (editKotlinApplication('', ctx.startup, appName) as { snippet: string }).snippet : undefined);
    }
  } else if (!pkg) {
    pb.manual('Start Clikgate', 'The module has no namespace or applicationId, so the setup command can\'t place an Application class.');
  } else {
    const dir = path.join(mod.moduleDir, 'src', 'main', exists(path.join(mod.moduleDir, 'src', 'main', 'kotlin')) ? 'kotlin' : 'java', ...pkg.split('.'));
    const appRel = rel(ctx.root, path.join(dir, 'ClikgateApplication.kt'));
    const existing = pb.current(appRel);
    if (existing === null) pb.change(appRel, newKotlinApplication(pkg, ctx.startup), 'start Clikgate (new Application class)');
    else pb.done(`Android: ${appRel}`);
    const m = pb.current(manifestRel)!;
    const withName = setApplicationName(m, '.ClikgateApplication');
    if (withName !== m) pb.change(manifestRel, withName, 'register ClikgateApplication');
  }

  // Activity: hand intents to the SDK.
  if (mod.launcherActivity) {
    const file = findClassFile(mod.moduleDir, pkg, mod.launcherActivity);
    const className = mod.launcherActivity.split('.').pop()!;
    if (file && file.endsWith('.kt')) {
      const r = rel(ctx.root, file);
      source(pb, r, editKotlinActivity(pb.current(r)!, className, r), 'hand links to Clikgate', `Android: link handling in ${r}`);
    } else {
      const res = editKotlinActivity('', className, mod.launcherActivity);
      pb.manual('Hand links to Clikgate', `Call Clikgate.handleIntent(this, intent) in ${className}.onCreate and onNewIntent.`, res.kind === 'manual' ? res.snippet : undefined);
    }
  }
}

// ---------------------------------------------------------------------------------- Native iOS

const IOS_PACKAGE = SDK.ios.spm.replace('https://', '');

/** True when the Xcode project already has the Clikgate Swift package (any product of it). */
function hasIosSwiftPackage(ios: IosProject): boolean {
  return read(ios.pbxproj).includes(IOS_PACKAGE);
}

/** The lines of a Podfile that add a pod of the Clikgate iOS SDK. */
function clikgatePodLines(podfile: string): string[] {
  return [...podfile.matchAll(/^[ \t]*(pod\s+['"]Clikgate(?:Engage|EngageBlocks|NotificationService)?(?:\/\w+)?['"][^\n#]*)/gm)].map((m) => m[1].trim());
}

/**
 * `handlePushOpened` and `setPushOptOut` are in a product of their own, and in no pod on CocoaPods: without it, an app
 * that calls them doesn't build.
 */
function planIosPushProduct(pb: PlanBuilder, ctx: PlanContext, swift: string[]): void {
  const ios = ctx.ios!;
  const name = SDK.ios.pushProduct;
  if (!swift.some((f) => /\.(handlePushOpened|setPushOptOut)\s*\(/.test(read(f)))) return;
  if (read(ios.pbxproj).includes(`productName = ${name};`)) return pb.done(`${name} Swift package product`);
  const why = `The app calls \`handlePushOpened\` or \`setPushOptOut\`, which are in a library of their own.`;
  const use = `, and \`import ${name}\` in the files that call them.`;
  if (hasIosSwiftPackage(ios) || !ios.podfile) {
    return pb.manual(`Add ${name}`, `${why} In Xcode: select the ${ios.target} target › General › Frameworks, Libraries, and Embedded Content › +, add the ${name} library from the Clikgate package (${SDK.ios.spm}, from ${SDK.ios.version})${use}`);
  }
  // The product brings the Clikgate SDK of its own package: with the pod as well, the app would have the SDK twice
  const podRel = rel(ctx.root, ios.podfile);
  const pods = clikgatePodLines(pb.current(podRel)!);
  const remove = pods.length ? ` 1. Remove ${pods.join('; ')} from ${podRel} and run \`pod install\`. 2.` : '';
  pb.manual(`Add ${name}`, `${why} It comes with Swift Package Manager, together with the Clikgate SDK, so the app takes both from the Swift package instead of CocoaPods (your other pods stay).${remove} In Xcode: File › Add Package Dependencies…, enter ${SDK.ios.spm}, choose "Up to Next Major Version" from ${SDK.ios.version}, add the ${SDK.ios.pod} and ${name} libraries to the ${ios.target} target${use}`);
}

function planIos(pb: PlanBuilder, ctx: PlanContext): void {
  const ios = ctx.ios!;
  if (hasIosSwiftPackage(ios)) {
    pb.done('Clikgate Swift package');
    const podRel = ios.podfile ? rel(ctx.root, ios.podfile) : '';
    const pods = podRel ? clikgatePodLines(pb.current(podRel)!) : [];
    if (pods.length) {
      pb.manual(
        'Remove the Clikgate pod',
        `The app has the Clikgate Swift package, and ${podRel} still has ${pods.join('; ')}. Remove that from ${podRel} and run \`pod install\`: the app must not have the SDK twice.`
      );
    }
  } else if (ios.podfile) {
    const podRel = rel(ctx.root, ios.podfile);
    const text = pb.current(podRel)!;
    if (/pod\s+['"]Clikgate['"/]/.test(text)) pb.done(`pod '${SDK.ios.pod}'`);
    else {
      const t = new RegExp(`^([ \\t]*)target\\s+['"]${ios.target}['"]\\s+do[ \\t]*$`, 'm').exec(text);
      if (t) {
        const indent = t[1] + '  ';
        const at = t.index + t[0].length;
        const block = `\n${indent}# clikgate-setup:start\n${indent}pod '${SDK.ios.pod}', '${SDK.ios.podConstraint}'\n${indent}# clikgate-setup:end`;
        pb.change(podRel, text.slice(0, at) + block + text.slice(at), `add pod '${SDK.ios.pod}', '${SDK.ios.podConstraint}'`);
      } else pb.manual('Add the Clikgate pod', `Add pod '${SDK.ios.pod}', '${SDK.ios.podConstraint}' to the ${ios.target} target in ${podRel}.`);
    }
  } else {
    pb.manual(
      'Add the Clikgate Swift package',
      `In Xcode: File › Add Package Dependencies…, enter ${SDK.ios.spm}, choose "Up to Next Major Version" from ${SDK.ios.version}, and add the Clikgate library to the ${ios.target} target. If Clikgate sends pushes for your flows, add the ${SDK.ios.pushProduct} library too: \`handlePushOpened\` and \`setPushOptOut\` are in it (\`import ${SDK.ios.pushProduct}\`). (The setup command doesn't edit Swift package references in project.pbxproj: Xcode writes several linked objects for them and a partial edit would break the project.)`
    );
  }
  const swift = targetSwiftFiles(ios);
  planIosPushProduct(pb, ctx, swift);
  planEngage(pb, ctx);
  nativeLinks(pb, ctx, false);
  uriScheme(pb, ctx);

  const swiftUI = swift.find((f) => /@main\s+struct\s+\w+\s*:\s*(SwiftUI\.)?App\b/.test(read(f)));
  const appDelegate = swift.find((f) => /class\s+\w+\s*:[^{]*UIApplicationDelegate/.test(read(f)));
  const sceneDelegate = swift.find((f) => /class\s+\w+\s*:[^{]*UIWindowSceneDelegate/.test(read(f)));
  if (swiftUI) {
    const r = rel(ctx.root, swiftUI);
    source(pb, r, editSwiftUIApp(pb.current(r)!, ctx.startup, r), 'start Clikgate; .onOpenURL and .onContinueUserActivity', `iOS: start-up code in ${r}`);
  } else if (appDelegate) {
    const r = rel(ctx.root, appDelegate);
    source(pb, r, editUIKitAppDelegate(pb.current(r)!, ctx.startup, r, !sceneDelegate), sceneDelegate ? 'start Clikgate' : 'start Clikgate; forward URLs and user activities', `iOS: start-up code in ${r}`);
    if (sceneDelegate) {
      const s = rel(ctx.root, sceneDelegate);
      source(pb, s, editUIKitSceneDelegate(pb.current(s)!, s), 'forward Universal Links and URLs to Clikgate', `iOS: link forwarding in ${s}`);
    }
  } else {
    pb.manual('Start Clikgate', `No SwiftUI App or UIKit AppDelegate found in ${ios.target}/. Call Clikgate.configure at launch and forward URLs (see docs).`);
  }
  if (appDelegate || swiftUI || objcAppDelegates(ios).length) planIosPushForward(pb, ios, 'native', Boolean(swiftUI));
}


// ------------------------------------------------------------------- Clikgate Engage (in-app messages)

const ENGAGE_COORD = `${ENGAGE.android.group}:${ENGAGE.android.artifact}`;

/** True when the project already depends on the Clikgate Engage package. */
export function hasEngageDependency(root: string, platform: Platform, android?: AndroidModule, ios?: IosProject): boolean {
  const file = (f: string) => (exists(f) ? read(f) : '');
  if (platform === 'flutter') return Boolean(dependencyConstraint(file(path.join(root, 'pubspec.yaml')), ENGAGE.flutter.package));
  if (platform === 'react-native' || platform === 'expo') {
    return Boolean(parseJsonc<{ dependencies?: Record<string, string> }>(file(path.join(root, 'package.json')) || '{}').dependencies?.[ENGAGE.reactNative.package]);
  }
  if (platform === 'android') return Boolean(android && (file(android.buildFile).includes(ENGAGE_COORD) || (android.catalog && file(android.catalog).includes(`"${ENGAGE.android.artifact}"`))));
  if (!ios) return false;
  // Swift Package Manager only, also in apps with a Podfile: CocoaPods has no pod of the add-on
  return file(ios.pbxproj).includes(`productName = ${ENGAGE.ios.product};`);
}

/** Adds the Clikgate Engage package next to the Clikgate SDK, and says how to build the signing keys into the app. */
function planEngage(pb: PlanBuilder, ctx: PlanContext): void {
  if (!ctx.engage) return;
  const label = 'Clikgate Engage (in-app messages)';
  if (ctx.platform === 'flutter') {
    const pubspec = pb.current('pubspec.yaml')!;
    const existing = dependencyConstraint(pubspec, ENGAGE.flutter.package);
    if (existing) {
      pb.done(`${ENGAGE.flutter.package} dependency`);
      outdated(pb, ENGAGE.flutter.package, existing, ENGAGE.flutter.constraint, ENGAGE.flutter.minimum, 'pubspec.yaml');
    } else pb.change('pubspec.yaml', addPubDependency(pubspec, ENGAGE.flutter.package, ENGAGE.flutter.constraint), `add ${ENGAGE.flutter.package} ${ENGAGE.flutter.constraint} (${label})`);
  } else if (ctx.platform === 'react-native' || ctx.platform === 'expo') {
    const pkg = pb.current('package.json');
    if (pkg !== null) {
      const deps = parseJsonc<{ dependencies?: Record<string, string> }>(pkg).dependencies ?? {};
      const current = deps[ENGAGE.reactNative.package];
      if (current) {
        pb.done(`${ENGAGE.reactNative.package} dependency`);
        outdated(pb, ENGAGE.reactNative.package, current, ENGAGE.reactNative.constraint, ENGAGE.reactNative.minimum, 'package.json');
      } else pb.change('package.json', addPackageDependency(pkg, ENGAGE.reactNative.package, ENGAGE.reactNative.constraint), `add ${ENGAGE.reactNative.package} ${ENGAGE.reactNative.constraint} (${label})`);
    }
  } else if (ctx.platform === 'android') {
    const mod = ctx.android!;
    const buildRel = rel(ctx.root, mod.buildFile);
    const build = pb.current(buildRel)!;
    const catalog = mod.catalog ? pb.current(rel(ctx.root, mod.catalog)) : null;
    if (build.includes(ENGAGE_COORD) || catalog?.includes(`"${ENGAGE.android.artifact}"`)) pb.done(`${ENGAGE_COORD} dependency`);
    else {
      const coord = `${ENGAGE_COORD}:${ENGAGE.android.version}`;
      pb.change(buildRel, addGradleDependency(build, mod.kotlinDsl ? `implementation("${coord}")` : `implementation '${coord}'`), `add ${coord} (${label})`);
    }
  } else if (ctx.ios) {
    if (read(ctx.ios.pbxproj).includes(`productName = ${ENGAGE.ios.product};`)) pb.done(`${ENGAGE.ios.product} Swift package product`);
    else if (ctx.ios.podfile && !hasIosSwiftPackage(ctx.ios)) {
      // The add-on brings the Clikgate SDK of its own package: with the pod as well, the app would have the SDK twice
      const podRel = rel(ctx.root, ctx.ios.podfile);
      const pods = clikgatePodLines(pb.current(podRel)!);
      const remove = pods.length ? ` 1. Remove ${pods.join('; ')} from ${podRel} and run \`pod install\`. 2.` : '';
      pb.manual(
        `Add ${ENGAGE.ios.product}`,
        `In-app messages come with Swift Package Manager only, together with the Clikgate SDK, so the app takes both from the Swift package instead of CocoaPods (your other pods stay).${remove} In Xcode: File › Add Package Dependencies…, enter ${SDK.ios.spm}, choose "Up to Next Major Version" from ${SDK.ios.version}, and add the ${SDK.ios.pod} and ${ENGAGE.ios.product} libraries to the ${ctx.ios.target} target. Its Swift module is ${ENGAGE.ios.module}.`
      );
    } else {
      pb.manual(
        `Add ${ENGAGE.ios.product}`,
        `In Xcode: select the ${ctx.ios.target} target › General › Frameworks, Libraries, and Embedded Content › +, and add the ${ENGAGE.ios.product} library from the Clikgate package (${SDK.ios.spm}, from ${SDK.ios.version}). Its Swift module is ${ENGAGE.ios.module}.`
      );
    }
  }
  const platform = ctx.platform === 'expo' || ctx.platform === 'react-native' || ctx.platform === 'flutter' ? 'flutter-react-native' : ctx.platform;
  const snippet = signingKeysSnippets(['cgpk_live_…', 'cgpk_backup_…', 'cgpk_test_…']).find((x) => x.platform === platform)!;
  pb.manual(
    'In-app messages: your signing keys',
    `Your app shows only messages signed with your organisation's keys. Create them in ${SIGNING_KEYGEN_PATH} (or in your own key vault: \`${setupSubcommand('signing')} init --vault gcp|aws|azure\`), then build the three public keys into the app:`,
    snippet.lines.join('\n')
  );
}

export function buildPlan(ctx: PlanContext): Plan {
  const pb = new PlanBuilder(ctx.root);
  switch (ctx.platform) {
    case 'flutter': planFlutter(pb, ctx); break;
    case 'react-native': planReactNative(pb, ctx); break;
    case 'expo': planExpo(pb, ctx); break;
    case 'android': planAndroid(pb, ctx); break;
    case 'ios': planIos(pb, ctx); break;
  }
  return pb.build();
}
