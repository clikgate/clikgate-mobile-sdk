/**
 * The bridge, checked as text: the codegen specs, the Kotlin and the Objective-C++ / Swift code
 * and the package's settings must name the same module, methods, views, props, events and
 * versions. A name that drifts on one side is a call that silently does nothing on a phone.
 */
import { readFileSync, readdirSync } from 'fs';
import { join } from 'path';

import { ACTION_EVENT } from '../internal/native';
import { BRIDGE, BRIDGE_OLDEST, VERSION } from '../version';

const ROOT = join(__dirname, '..', '..');
const read = (...parts: string[]) => readFileSync(join(ROOT, ...parts), 'utf8');
const KOTLIN_DIR = join(
  'android',
  'src',
  'main',
  'java',
  'com',
  'clikgate',
  'reactnative',
  'messages'
);
const kotlin = (name: string) => read(KOTLIN_DIR, name);
const pkg = JSON.parse(read('package.json'));

const moduleSpec = read('src', 'specs', 'NativeClikgateMessages.ts');
const placeSpec = read('src', 'specs', 'ClikgatePlaceViewNativeComponent.ts');
const kotlinModule = kotlin('ClikgateMessagesModule.kt');
const objcModule = read('ios', 'RNClikgateMessages.mm');
const swift = read('ios', 'ClikgateMessagesRN.swift');

interface Method {
  name: string;
  params: string[];
  promise: boolean;
}

/** The methods of the TurboModule spec, as written in the TypeScript interface. */
function specMethods(): Method[] {
  const body = moduleSpec.slice(
    moduleSpec.indexOf('export interface Spec'),
    moduleSpec.indexOf('\n}\n', moduleSpec.indexOf('export interface Spec'))
  );
  const methods: Method[] = [];
  for (const m of body.matchAll(/^\s{2}(\w+)\(([^)]*)\):\s*([^;]+);/gm)) {
    methods.push({
      name: m[1]!,
      params: m[2]!
        .split(',')
        .map((p) => p.trim().split(':')[0]!.trim())
        .filter((p) => p.length > 0),
      promise: m[3]!.startsWith('Promise<'),
    });
  }
  return methods;
}

const METHODS = specMethods();

describe('the native module', () => {
  it('the spec lists the methods this test knows', () => {
    expect(METHODS.map((m) => m.name)).toEqual([
      'info',
      'configure',
      'setTheme',
      'setLanguage',
      'setScreen',
      'setEnabled',
      'attachOverlays',
      'registerActions',
      'registerPaths',
      'actionFailed',
      'placeFailed',
      'pair',
      'checkSetup',
      'clearCache',
      'setDebugLog',
      'addListener',
      'removeListeners',
    ]);
  });

  it('has one name everywhere', () => {
    const name = /TurboModuleRegistry\.get<Spec>\('(\w+)'\)/.exec(
      moduleSpec
    )![1]!;
    expect(name).toBe('ClikgateMessages');
    expect(kotlinModule).toContain(`const val NAME = "${name}"`);
    expect(objcModule).toContain(`RCT_EXPORT_MODULE(${name})`);
    expect(Object.keys(pkg.codegenConfig.ios.modulesProvider)).toEqual([name]);
    const objcClass = pkg.codegenConfig.ios.modulesProvider[name];
    expect(objcModule).toContain(`@implementation ${objcClass}`);
    expect(read('ios', `${objcClass}.h`)).toContain(
      `@interface ${objcClass} : RCTEventEmitter <Native${name}Spec>`
    );
    expect(kotlinModule).toContain(`: Native${name}Spec(reactContext)`);
    expect(read('ios', `${objcClass}.h`)).toContain(
      `#import <${pkg.codegenConfig.name}/${pkg.codegenConfig.name}.h>`
    );
  });

  it.each(METHODS.map((m) => [m.name, m] as const))(
    'Kotlin implements %s as the spec says',
    (_name, method) => {
      const count = method.params.length + (method.promise ? 1 : 0);
      const found = new RegExp(`override fun ${method.name}\\(([^)]*)\\)`).exec(
        kotlinModule
      );
      expect(found).not.toBeNull();
      const params = found![1]!.split(',').filter((p) => p.trim().length > 0);
      expect(params).toHaveLength(count);
      if (method.promise) expect(params.at(-1)).toMatch(/:\s*Promise$/);
    }
  );

  it.each(
    METHODS.filter(
      (m) => !['addListener', 'removeListeners'].includes(m.name)
    ).map((m) => [m.name, m] as const)
  )('Objective-C++ implements %s as the spec says', (_name, method) => {
    const parts = method.params.map((p, i) =>
      i === 0 ? `${method.name}:\\([^)]+\\)\\w+` : `\\s+${p}:\\([^)]+\\)\\w+`
    );
    let selector = method.params.length === 0 ? method.name : parts.join('');
    if (method.promise) {
      selector +=
        method.params.length === 0
          ? ':\\(RCTPromiseResolveBlock\\)resolve\\s+reject:\\(RCTPromiseRejectBlock\\)reject'
          : '\\s+resolve:\\(RCTPromiseResolveBlock\\)resolve\\s+reject:\\(RCTPromiseRejectBlock\\)reject';
    }
    expect(objcModule).toMatch(
      new RegExp(`^- \\([^)]+\\)${selector}\\s*$`, 'm')
    );
  });

  it('every call into the add-on from Objective-C++ goes through the Swift class, on the main thread', () => {
    const calls =
      objcModule.match(/\[\[ClikgateMessagesRN shared\] \w+/g) ?? [];
    expect(calls.length).toBeGreaterThanOrEqual(12);
    for (const call of calls) {
      const selector = call.split(' ').pop()!;
      expect(swift).toMatch(new RegExp(`@objc public func ${selector}\\(`));
    }
    // Each of them sits inside an onMain block; info answers without touching anything
    const outside = objcModule
      .split('\n')
      .filter(
        (line) =>
          line.includes('ClikgateMessagesRN shared') && !/^\s{4,}/.test(line)
      );
    expect(outside).toEqual([]);
    expect(objcModule.match(/onMain\(\^\{/g)!.length).toBeGreaterThanOrEqual(
      12
    );
  });

  it('Kotlin never lets an exception out of a call', () => {
    const bodies = kotlinModule.split(/\n {2}override fun /).slice(1);
    for (const body of bodies) {
      const name = body.slice(0, body.indexOf('('));
      if (['getName', 'info', 'addListener', 'removeListeners'].includes(name))
        continue;
      const end =
        body.indexOf('\n  }\n') === -1
          ? body.indexOf('\n')
          : body.indexOf('\n  }\n');
      const text = body.slice(0, Math.max(end, body.indexOf('\n')));
      expect([name, /quietly \{|try \{|ActionHub\.detach/.test(text)]).toEqual([
        name,
        true,
      ]);
    }
  });

  it('says the same bridge number and version as the JavaScript', () => {
    expect(BRIDGE_OLDEST).toBeLessThanOrEqual(BRIDGE);
    expect(kotlinModule).toContain(`const val BRIDGE = ${BRIDGE}\n`);
    expect(objcModule).toContain(`static const NSInteger kBridge = ${BRIDGE};`);
    expect(kotlinModule).toContain(`const val VERSION = "${VERSION}"`);
    expect(objcModule).toContain(
      `static NSString *const kVersion = @"${VERSION}";`
    );
    for (const key of ['"bridge"', '"version"', '"platform"']) {
      expect(kotlinModule).toContain(`(${key}`);
      expect(objcModule).toContain(`@${key}`);
    }
  });

  it('sends custom actions under one event name, with a key and values', () => {
    expect(ACTION_EVENT).toBe('ClikgateMessagesAction');
    expect(kotlinModule).toContain(
      `const val EVENT_ACTION = "${ACTION_EVENT}"`
    );
    expect(objcModule).toContain(`kActionEvent = @"${ACTION_EVENT}"`);
    expect(kotlinModule).toMatch(/putString\("key", key\)/);
    expect(kotlinModule).toMatch(/putMap\("values", given\)/);
    expect(objcModule).toMatch(/@"key" : key, @"values" : values/);
  });

  it('answers configure with ok and reason on both platforms', () => {
    for (const source of [kotlinModule, swift]) {
      expect(source).toContain('"ok"');
      expect(source).toContain('"reason"');
      expect(source).toContain('"no_signing_keys"');
    }
    for (const key of [
      'signingKeys',
      'languages',
      'language',
      'theme',
      'actions',
      'paths',
      'screen',
      'enabled',
      'debugLog',
    ]) {
      expect(kotlinModule).toContain(`"${key}"`);
      expect(swift).toContain(`args["${key}"]`);
    }
  });
});

describe('the overlay host', () => {
  it('has no native view: one call of the module, on the main thread, into the add-on', () => {
    expect(moduleSpec).toMatch(/^\s{2}attachOverlays\(\): void;$/m);
    const kotlinCall = kotlinModule.slice(
      kotlinModule.indexOf('override fun attachOverlays()'),
      kotlinModule.indexOf('override fun registerActions(')
    );
    expect(kotlinCall).toMatch(
      /^override fun attachOverlays\(\) = quietly \{\s+UiThreadUtil\.runOnUiThread \{\s+quietly \{/
    );
    expect(kotlinCall).toContain(
      'ClikgateMessages.attach(activity ?: reactApplicationContext)'
    );
    expect(kotlinCall).toContain(
      'if (activity != null) EngageHooks.noticeScreen(activity)'
    );
    expect(objcModule).toMatch(
      /- \(void\)attachOverlays\s*\{\s*onMain\(\^\{\s*\[\[ClikgateMessagesRN shared\] attachOverlays\];\s*\}\);\s*\}/
    );
    expect(swift).toMatch(
      /@objc public func attachOverlays\(\) \{\s+ClikgateMessages\.attach\(\)\s+\}/
    );
  });

  it('the view that lets the Android add-on notice the screen in front is taken out again at once', () => {
    const hooks = kotlin('EngageHooks.kt');
    const notice = hooks.slice(
      hooks.indexOf('fun noticeScreen(activity: Activity)')
    );
    expect(notice).toContain('findViewById<ViewGroup>(android.R.id.content)');
    expect(notice).toContain(
      'content.addView(beacon, ViewGroup.LayoutParams(0, 0))'
    );
    // In the window already: out again in the same turn. Not yet: out just after it has been in it
    expect(notice).toMatch(
      /if \(beacon\.isAttachedToWindow\) \{\s+content\.removeView\(beacon\)\s+return\s+\}/
    );
    expect(notice).toMatch(
      /override fun onViewAttachedToWindow\(view: View\) \{\s+view\.post \{\s+try \{\s+\(view\.parent as\? ViewGroup\)\?\.removeView\(view\)/
    );
  });

  it('nothing else of it exists: no spec, no view manager, no component view', () => {
    expect(readdirSync(join(ROOT, 'src', 'specs')).sort()).toEqual([
      'ClikgatePlaceViewNativeComponent.ts',
      'NativeClikgateMessages.ts',
      'codegenTypes.ts',
    ]);
    expect(Object.keys(pkg.codegenConfig.ios.componentProvider)).toEqual([
      'ClikgatePlaceView',
    ]);
    expect(kotlin('ClikgateMessagesPackage.kt')).toContain(
      'listOf(ClikgatePlaceViewManager())'
    );
    const native = [
      ...readdirSync(join(ROOT, KOTLIN_DIR)),
      ...readdirSync(join(ROOT, 'ios')),
    ];
    expect(native.filter((file) => /overlay|host/i.test(file))).toEqual([]);
    expect(
      native.filter((file) => /ViewManager|View\.(mm|h)$/.test(file)).sort()
    ).toEqual([
      'ClikgatePlaceViewManager.kt',
      'RNClikgatePlaceView.h',
      'RNClikgatePlaceView.mm',
    ]);
  });
});

describe('the native view of a place', () => {
  const views = [
    {
      spec: placeSpec,
      kotlinFile: 'ClikgatePlaceViewManager.kt',
      objc: 'RNClikgatePlaceView',
    },
  ];

  it.each(views.map((v) => [v.objc, v] as const))(
    '%s has one name everywhere',
    (_objc, view) => {
      const name = /codegenNativeComponent<NativeProps>\(\s*'(\w+)'\s*\)/.exec(
        view.spec
      )![1]!;
      const manager = kotlin(view.kotlinFile);
      expect(manager).toContain(`const val NAME = "${name}"`);
      expect(manager).toContain(`${name}ManagerInterface<`);
      expect(manager).toContain(`${name}ManagerDelegate(this)`);
      expect(pkg.codegenConfig.ios.componentProvider[name]).toBe(view.objc);
      const mm = read('ios', `${view.objc}.mm`);
      expect(mm).toContain(`@implementation ${view.objc}`);
      expect(mm).toContain(
        `concreteComponentDescriptorProvider<${name}ComponentDescriptor>()`
      );
      expect(mm).toContain(`std::make_shared<const ${name}Props>()`);
      expect(mm).toContain(`Class<RCTComponentViewProtocol> ${name}Cls(void)`);
      expect(mm).toContain(`return ${view.objc}.class;`);
      expect(mm).toContain(
        `<react/renderer/components/${pkg.codegenConfig.name}/ComponentDescriptors.h>`
      );
      expect(kotlin('ClikgateMessagesPackage.kt')).toContain(
        `${view.kotlinFile.replace('.kt', '')}()`
      );
    }
  );

  it('the place view takes the same props on both platforms', () => {
    const declared = placeSpec.slice(
      placeSpec.indexOf('export interface NativeProps'),
      placeSpec.indexOf(
        '\n}\n',
        placeSpec.indexOf('export interface NativeProps')
      )
    );
    const props = [
      ...declared.matchAll(/^\s{2}(\w+)\??: (?:string|boolean)/gm),
    ].map((m) => m[1]!);
    expect(props).toEqual(['placeKey', 'screenName']);
    const manager = kotlin('ClikgatePlaceViewManager.kt');
    const mm = read('ios', 'RNClikgatePlaceView.mm');
    for (const prop of props) {
      expect(manager).toContain(`@ReactProp(name = "${prop}")`);
      expect(manager).toMatch(
        new RegExp(
          `override fun set${prop[0]!.toUpperCase()}${prop.slice(1)}\\(`
        )
      );
      expect(mm).toContain(`next.${prop}`);
    }
  });

  it('the place view sends its height under one event name, with the same two fields', () => {
    expect(placeSpec).toMatch(
      /onPlaceHeight\?: DirectEventHandler<PlaceHeightEvent>/
    );
    expect(placeSpec).toMatch(/height: Double;/);
    expect(placeSpec).toMatch(/animated: boolean;/);
    const view = kotlin('RNClikgatePlaceView.kt');
    expect(view).toContain('const val NAME = "topPlaceHeight"');
    expect(view).toContain('putDouble("height", height)');
    expect(view).toContain('putBoolean("animated", animated)');
    expect(kotlin('ClikgatePlaceViewManager.kt')).toContain(
      'mapOf(PlaceHeightEvent.NAME to mapOf("registrationName" to "onPlaceHeight"))'
    );
    const mm = read('ios', 'RNClikgatePlaceView.mm');
    expect(mm).toContain(
      'ClikgatePlaceViewEventEmitter::OnPlaceHeight event{};'
    );
    expect(mm).toContain('event.height =');
    expect(mm).toContain('event.animated =');
    expect(mm).toContain('.onPlaceHeight(event);');
  });

  it('a place is never recycled into another one on iOS', () => {
    const mm = read('ios', 'RNClikgatePlaceView.mm');
    expect(mm).toMatch(/\+ \(BOOL\)shouldBeRecycled\s*\{\s*return NO;\s*\}/);
    expect(mm).toMatch(
      /- \(void\)prepareForRecycle\s*\{\s*\[super prepareForRecycle\];\s*\[_container clear\];/
    );
  });
});

describe('what the native code may use', () => {
  const kotlinFiles = readdirSync(join(ROOT, KOTLIN_DIR)).filter((f) =>
    f.endsWith('.kt')
  );
  const iosFiles = readdirSync(join(ROOT, 'ios'));

  it('Kotlin: the add-on, React Native and the platform, nothing else', () => {
    expect(kotlinFiles.length).toBeGreaterThanOrEqual(7);
    for (const file of kotlinFiles) {
      const imports = [...kotlin(file).matchAll(/^import (\S+)/gm)].map(
        (m) => m[1]!
      );
      for (const name of imports) {
        expect([
          file,
          name,
          /^(com\.clikgate\.messages\.|com\.facebook\.react\.|android\.|java\.)/.test(
            name
          ),
        ]).toEqual([file, name, true]);
      }
    }
  });

  it('Swift: the add-on, Foundation and UIKit, nothing else', () => {
    const imports = [...swift.matchAll(/^import (\S+)/gm)]
      .map((m) => m[1]!)
      .sort();
    expect(imports).toEqual(['ClikgateMessages', 'Foundation', 'UIKit']);
  });

  it('no thread, network call, file, timer, web view or reflection of its own; nothing is written to a log', () => {
    const forbidden =
      /\bThread\(|Executors\.|HttpURLConnection|OkHttp|URLSession|java\.io\.File|FileManager|Timer\b|Handler\(|DispatchQueue\.global|sleep\(|WebView|WKWebView|Class\.forName|NSClassFromString|performSelector|NSLog\(|print\(|Log\.[dweiv]\(|os_log/;
    for (const file of kotlinFiles) {
      const hits = kotlin(file)
        .split('\n')
        .filter((line) => forbidden.test(line));
      expect([file, hits]).toEqual([file, []]);
    }
    for (const file of iosFiles.filter((f) => /\.(mm|swift|h)$/.test(f))) {
      const hits = read('ios', file)
        .split('\n')
        .filter((line) => forbidden.test(line));
      expect([file, hits]).toEqual([file, []]);
    }
  });

  it('the Clikgate SDK itself is never called: everything goes through the add-on', () => {
    for (const file of kotlinFiles)
      expect(kotlin(file)).not.toMatch(
        /com\.clikgate\.(?!messages\.|reactnative\.messages)/
      );
    expect(swift).not.toMatch(/import Clikgate\b|@_spi/);
  });
});

describe('links are opened by the native add-on, never here', () => {
  // A button's link (an app page by its path, a web address) is checked and opened by the native
  // add-on. Nothing in this package looks an address up, opens one or calls the network
  const sourceFiles = (dir: string): string[] =>
    readdirSync(join(ROOT, dir), { withFileTypes: true }).flatMap((entry) => {
      if (entry.isDirectory()) {
        return entry.name === '__tests__'
          ? []
          : sourceFiles(join(dir, entry.name));
      }
      return /\.tsx?$/.test(entry.name) ? [join(dir, entry.name)] : [];
    });

  it('the JavaScript has no Linking, no network call and no address in it', () => {
    const files = sourceFiles('src');
    expect(files.length).toBeGreaterThanOrEqual(18);
    const forbidden =
      /\bLinking\b|openURL|canOpenURL|openSettings|\bfetch\s*\(|XMLHttpRequest|WebSocket|sendBeacon|EventSource|https?:\/\/|\bURL\b|URLSearchParams/;
    for (const file of files) {
      const hits = read(file)
        .split('\n')
        .filter((line) => forbidden.test(line));
      expect([file, hits]).toEqual([file, []]);
    }
    // What it takes from React Native: the platform's name, the module and view registries, the
    // event emitter and the animation of a place's height. Nothing that leaves the app
    const taken = new Set<string>();
    for (const file of files) {
      for (const m of read(file).matchAll(
        /import\s+(?:type\s+)?\{([^}]*)\}\s+from\s+'react-native'/g
      )) {
        for (const name of m[1]!.split(',')) {
          const clean = name.trim().replace(/^type\s+/, '');
          if (clean.length > 0) taken.add(clean);
        }
      }
    }
    expect([...taken].sort()).toEqual([
      'Animated',
      'Easing',
      'HostComponent',
      'NativeEventEmitter',
      'NativeSyntheticEvent',
      'Platform',
      'StyleProp',
      'TurboModule',
      'TurboModuleRegistry',
      'ViewProps',
      'ViewStyle',
      'codegenNativeComponent',
    ]);
  });

  it('the native glue starts no screen, opens no address and names none', () => {
    const forbidden =
      /\bIntent\b|startActivity|PendingIntent|CustomTabs|Uri\.parse|openURL|canOpenURL|UIApplication|SFSafari|NSURL|\bURL\(|URLRequest|https?:\/\//;
    const files: Array<[string, string]> = [
      ...readdirSync(join(ROOT, KOTLIN_DIR))
        .filter((f) => f.endsWith('.kt'))
        .map((f): [string, string] => [f, kotlin(f)]),
      ...readdirSync(join(ROOT, 'ios'))
        .filter((f) => /\.(mm|swift|h)$/.test(f))
        .map((f): [string, string] => [f, read('ios', f)]),
    ];
    expect(files.length).toBeGreaterThanOrEqual(13);
    for (const [name, text] of files) {
      const hits = text.split('\n').filter((line) => forbidden.test(line));
      expect([name, hits]).toEqual([name, []]);
    }
  });
});

describe('a preview ID is the native add-on’s own', () => {
  it('no method, argument, prop, event field or text of the bridge names a preview or a phone', () => {
    // The add-on makes a phone's preview ID when it is paired and checks it against the signed
    // text of a preview. Were there a word for it in the bridge, JavaScript could say it
    const code = (text: string) =>
      text
        .split('\n')
        .filter((line) => !/^\s*(\/\/|\/\*|\*|#)/.test(line))
        .join('\n');
    const sources: Array<[string, string]> = [
      ['module spec', moduleSpec],
      ['place spec', placeSpec],
      ...readdirSync(join(ROOT, KOTLIN_DIR))
        .filter((f) => f.endsWith('.kt'))
        .map((f): [string, string] => [f, kotlin(f)]),
      ...readdirSync(join(ROOT, 'ios'))
        .filter((f) => /\.(mm|swift|h)$/.test(f))
        .map((f): [string, string] => [f, read('ios', f)]),
    ];
    expect(sources.length).toBeGreaterThanOrEqual(15);
    for (const [name, text] of sources) {
      const hits = code(text)
        .split('\n')
        // (React Native's own call for sending an event to JavaScript is named emitDeviceEvent)
        .filter((line) =>
          /preview|device|installation/i.test(
            line.replace(/emitDeviceEvent/g, '')
          )
        );
      expect([name, hits]).toEqual([name, []]);
    }
  });

  it('pairing crosses the bridge as one text in and one boolean out', () => {
    expect(moduleSpec).toMatch(/pair\(text: string\): Promise<boolean>;/);
    expect(kotlinModule).toMatch(
      /override fun pair\(text: String, promise: Promise\)/
    );
    expect(kotlinModule).toMatch(
      /ClikgateMessages\.pair\(text\) \{ paired -> answer\(paired\) \}/
    );
    expect(swift).toMatch(/ClikgateMessages\.pair\(code: text\) \{ paired in/);
    expect(objcModule).toMatch(/resolve\(@\(paired\)\);/);
  });
});

describe('the native packages this bridge is built on', () => {
  it('Gradle and CocoaPods ask for the same release line of the add-on', () => {
    const gradle = read('android', 'build.gradle');
    const version =
      /findProperty\("clikgate\.engageVersion"\) \?: "(\d+)\.(\d+)\.(\d+)"/.exec(
        gradle
      )!;
    expect(gradle).toContain(
      'implementation "com.clikgate:clikgate-engage:${clikgateEngageVersion}"'
    );
    const podspec = read('clikgate-react-native-engage.podspec');
    expect(podspec).toContain(
      `s.dependency "ClikgateEngage", "~> ${version[1]}.${version[2]}.${version[3]}"`
    );
    expect(podspec).toContain('s.version      = package["version"]');
  });

  it('the Android package name is this package’s own, apart from the Clikgate SDK’s', () => {
    expect(pkg.codegenConfig.android.javaPackageName).toBe(
      'com.clikgate.reactnative.messages'
    );
    expect(read('android', 'build.gradle')).toContain(
      'namespace "com.clikgate.reactnative.messages"'
    );
    expect(pkg.codegenConfig.name).toBe('RNClikgateMessagesSpec');
  });
});
