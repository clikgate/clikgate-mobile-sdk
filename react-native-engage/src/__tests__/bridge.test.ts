/**
 * The bridge, checked as text: the codegen specs, the Kotlin and the Objective-C++ / Swift code
 * and the package's settings must name the same module, methods, views, props, events and
 * versions. A name that drifts on one side is a call that silently does nothing on a phone.
 */
import { readFileSync, readdirSync } from 'fs';
import { join } from 'path';

import { ACTION_EVENT, PATH_EVENT, VALUES_EVENT } from '../internal/native';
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
      'detachOverlays',
      'registerActions',
      'registerPaths',
      'actionFailed',
      'placeFailed',
      'setLocalVariables',
      'setValuesSource',
      'answerValues',
      'pair',
      'unpair',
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
      'wrapper',
    ]) {
      expect(kotlinModule).toContain(`"${key}"`);
      expect(swift).toContain(`args["${key}"]`);
    }
    for (const source of [kotlinModule, swift]) {
      expect(source).toContain('"keysKept"');
    }
  });
});

describe('the check interval reaches both native add-ons', () => {
  it('the spec names it among what configure takes', () => {
    expect(moduleSpec).toContain('checkIntervalSeconds');
  });

  it("Kotlin reads it as a number and sets Engage's checkInterval in seconds, unclamped", () => {
    expect(kotlinModule).toMatch(
      /if \(isNumber\(args, "checkIntervalSeconds"\)\) \{\s+quietly \{ ClikgateMessages\.checkInterval = with\(kotlin\.time\.Duration\) \{ args\.getDouble\("checkIntervalSeconds"\)\.seconds \} \}/
    );
    expect(kotlinModule).toMatch(
      /private fun isNumber\(args: ReadableMap, key: String\): Boolean = args\.hasKey\(key\) && args\.getType\(key\) == ReadableType\.Number/
    );
    // Set before the keys, which start the add-on
    expect(kotlinModule.indexOf('ClikgateMessages.checkInterval')).toBeLessThan(
      kotlinModule.indexOf('ClikgateMessages.setSigningKeys(keys)')
    );
    expect(kotlinModule).not.toMatch(/coerceIn|coerceAtLeast|coerceAtMost/);
  });

  it("Swift reads it as a number and sets Engage's checkInterval in seconds, unclamped", () => {
    expect(swift).toMatch(
      /if let seconds = \(args\["checkIntervalSeconds"\] as\? NSNumber\)\?\.doubleValue, seconds\.isFinite \{\s+ClikgateMessages\.configure\(checkInterval: seconds\)\s+\}/
    );
    expect(
      swift.indexOf('ClikgateMessages.configure(checkInterval:')
    ).toBeLessThan(
      swift.indexOf('ClikgateMessages.configure(signingKeys: keys)')
    );
    expect(swift).not.toMatch(/min\(max\(|\.clamped\(/);
    // The Objective-C++ module hands configure's whole dictionary to Swift
    expect(objcModule).toContain('resolve([impl configure:args]);');
  });

  it("the iOS stand-in declares the add-on's setting as the glue uses it", () => {
    const standIn = read(
      'scripts',
      'ios-addon-standin',
      'ClikgateMessagesStandIn.swift'
    );
    expect(standIn).toMatch(
      /@MainActor public static func configure\(checkInterval: TimeInterval\) \{\}/
    );
  });
});

describe('the overlay host', () => {
  it('has no native view: two calls of the module, on the main thread, into the add-on', () => {
    expect(moduleSpec).toMatch(/^\s{2}attachOverlays\(\): void;$/m);
    expect(moduleSpec).toMatch(/^\s{2}detachOverlays\(\): void;$/m);
    const kotlinAttach = kotlinModule.slice(
      kotlinModule.indexOf('override fun attachOverlays()'),
      kotlinModule.indexOf('override fun detachOverlays()')
    );
    // Messages may show over the app, and the add-on is started with the screen that is in front
    expect(kotlinAttach).toMatch(
      /^override fun attachOverlays\(\) = quietly \{\s+overlaysSaid = true\s+UiThreadUtil\.runOnUiThread \{\s+quietly \{\s+EngageHooks\.overlays\(true\)\s+EngageHooks\.attach\(reactApplicationContext, reactApplicationContext\.currentActivity\)/
    );
    const kotlinDetach = kotlinModule.slice(
      kotlinModule.indexOf('override fun detachOverlays()'),
      kotlinModule.indexOf('override fun registerActions(')
    );
    expect(kotlinDetach).toMatch(
      /^override fun detachOverlays\(\) = quietly \{\s+overlaysSaid = true\s+UiThreadUtil\.runOnUiThread \{ quietly \{ EngageHooks\.overlays\(false\) \} \}/
    );
    for (const call of ['attachOverlays', 'detachOverlays']) {
      expect(objcModule).toMatch(
        new RegExp(
          `- \\(void\\)${call}\\s*\\{\\s*onMain\\(\\^\\{\\s*\\[\\[ClikgateMessagesRN shared\\] ${call}\\];\\s*\\}\\);\\s*\\}`
        )
      );
    }
    expect(swift).toMatch(
      /@objc public func attachOverlays\(\) \{\s+overlaysSaid = true\s+EngageHooks\.overlays\(true\)\s+ClikgateMessages\.attach\(\)\s+\}/
    );
    expect(swift).toMatch(
      /@objc public func detachOverlays\(\) \{\s+overlaysSaid = true\s+EngageHooks\.overlays\(false\)\s+\}/
    );
  });

  it('until a host says otherwise in a run of the JavaScript, and when that run ends, no message may show over the app', () => {
    // At the start, before anything else the add-on is given
    expect(kotlinModule).toMatch(
      /if \(!overlaysSaid\) \{\s+overlaysSaid = true\s+EngageHooks\.overlays\(false\)\s+\}/
    );
    expect(swift).toMatch(
      /if !overlaysSaid \{\s+overlaysSaid = true\s+EngageHooks\.overlays\(false\)\s+\}/
    );
    // And when the module of that run goes
    expect(kotlinModule).toMatch(
      /override fun invalidate\(\) \{[\s\S]{0,120}ActionHub\.detach\(this\)[\s\S]{0,160}EngageHooks\.overlays\(false\)[\s\S]{0,40}super\.invalidate\(\)/
    );
    expect(swift).toMatch(
      /public func forget\(_ module: AnyObject\) \{[\s\S]{0,260}overlaysSaid = false\s+EngageHooks\.overlays\(false\)\s+\}/
    );
  });

  it('the host is what lets a pop-up through: each add-on is told whether one may show, in one place', () => {
    expect(kotlin('EngageHooks.kt')).toMatch(
      /fun overlays\(allowed: Boolean\) \{\s+ClikgateMessagesHost\.setPopUpsAllowed\(allowed\)\s+\}/
    );
    expect(swift).toMatch(
      /static func overlays\(_ allowed: Bool\) \{\s+ClikgateMessages\.setPopUpsAllowed\(allowed\)\s+\}/
    );
    // Nowhere else, and never a word of this package's own in its place
    for (const file of readdirSync(join(ROOT, KOTLIN_DIR))) {
      expect([
        file,
        (kotlin(file).match(/setPopUpsAllowed/g) ?? []).length,
      ]).toEqual([file, file === 'EngageHooks.kt' ? 1 : 0]);
    }
    expect(swift.match(/setPopUpsAllowed/g)).toHaveLength(1);
    // Every way to it is one of the three: the start, a host that came, a host that went
    expect(
      kotlinModule.match(/EngageHooks\.overlays\((true|false)\)/g)
    ).toEqual([
      'EngageHooks.overlays(false)',
      'EngageHooks.overlays(false)',
      'EngageHooks.overlays(true)',
      'EngageHooks.overlays(false)',
    ]);
    expect(swift.match(/EngageHooks\.overlays\((true|false)\)/g)).toEqual([
      'EngageHooks.overlays(false)',
      'EngageHooks.overlays(false)',
      'EngageHooks.overlays(true)',
      'EngageHooks.overlays(false)',
    ]);
  });

  it('Android: the add-on’s own call for a host that starts late is used, and no view of this package is put into the app’s screen', () => {
    const hooks = kotlin('EngageHooks.kt');
    expect(hooks).toMatch(
      /fun attach\(context: Context, activity: Activity\?\) \{\s+if \(activity != null\) ClikgateMessagesHost\.attach\(activity\) else ClikgateMessages\.attach\(context\)\s+\}/
    );
    // At the start, after the add-on was told that no pop-up may show and before it is given the
    // keys: it follows the app's screens from then on, host or no host (it asks about a pairing
    // link that opened the app, and knows when the app is in front)
    const configure = kotlinModule.slice(
      kotlinModule.indexOf('override fun configure('),
      kotlinModule.indexOf('override fun setTheme(')
    );
    expect(configure).toMatch(
      /EngageHooks\.overlays\(false\)\s+\}\s+(\/\/[^\n]*\n\s+)*UiThreadUtil\.runOnUiThread \{\s+quietly \{ EngageHooks\.attach\(reactApplicationContext, reactApplicationContext\.currentActivity\) \}\s+\}/
    );
    expect(configure.indexOf('EngageHooks.attach(')).toBeLessThan(
      configure.indexOf('ClikgateMessages.setSigningKeys(')
    );
    // And again when a host comes, and each time the app's screen comes to the front after the
    // start: JavaScript may have started in-app messages with no screen up yet (an app woken in
    // the background), and the add-on takes a screen it already knows of once
    expect(kotlinModule.match(/EngageHooks\.attach\(/g)).toHaveLength(3);
    expect(kotlinModule).toMatch(
      /override fun onHostResume\(\) \{\s+if \(started\) quietly \{ EngageHooks\.attach\(reactApplicationContext, reactApplicationContext\.currentActivity\) \}\s+\}/
    );
    expect(configure).toMatch(
      /if \(!started\) \{\s+started = true\s+reactApplicationContext\.addLifecycleEventListener\(screens\)\s+\}/
    );
    // Nothing of it outlives the run of the JavaScript that started it
    expect(kotlinModule).toMatch(
      /override fun invalidate\(\) \{\s+started = false\s+quietly \{ reactApplicationContext\.removeLifecycleEventListener\(screens\) \}/
    );
    for (const file of readdirSync(join(ROOT, KOTLIN_DIR))) {
      const text = kotlin(file);
      expect([
        file,
        /findViewById|android\.R\.id\.content|decorView/.test(text),
      ]).toEqual([file, false]);
      // The one view this package adds to anything is the add-on's place, inside its own view
      const added = text.match(/addView\(/g) ?? [];
      expect([file, added.length]).toEqual([
        file,
        file === 'RNClikgatePlaceView.kt' ? 1 : 0,
      ]);
    }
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

describe('what the add-ons offer a host is used, each call in one place', () => {
  const hooks = kotlin('EngageHooks.kt');
  const place = kotlin('RNClikgatePlaceView.kt');

  it('a place that React Native makes again goes on with the showing it left: a view is counted once', () => {
    // Every native place this package makes, as it is made
    expect(place).toMatch(
      /val native = ClikgatePlaceView\([^)]*\)\s+place = native\s+(\/\/[^\n]*\n\s+)*EngageHooks\.keepShowing\(native\)/
    );
    expect(place.match(/(?<![A-Za-z])ClikgatePlaceView\(/g)).toHaveLength(1);
    expect(hooks).toMatch(
      /fun keepShowing\(place: ClikgatePlaceView\) \{\s+ClikgateMessagesHost\.keepShowing\(place\)\s+\}/
    );
    expect(swift).toMatch(
      /let view = ClikgatePlaceView\(key: wanted, screen: [^\n]*\)\s+(\/\/[^\n]*\n\s+)*EngageHooks\.keepShowing\(view\)/
    );
    expect(swift.match(/ClikgatePlaceView\(key:/g)).toHaveLength(1);
    expect(swift).toMatch(
      /static func keepShowing\(_ place: ClikgatePlaceView\) \{\s+place\.keepShowing\(\)\s+\}/
    );
  });

  it('a place that names its screen is held to it by the add-on, so under another screen it counts no view', () => {
    expect(hooks).toMatch(
      /fun screen\(place: ClikgatePlaceView, name: String\?\) \{\s+ClikgateMessagesHost\.setScreen\(place, name\)\s+\}/
    );
    // As the place is made, and whenever the app names another screen for it
    expect(place).toMatch(
      /EngageHooks\.keepShowing\(native\)\s+EngageHooks\.screen\(native, screen\)/
    );
    expect(place).toMatch(
      /fun setScreenName\(value: String\?\) \{\s+screen = value\?\.takeIf \{ it\.isNotEmpty\(\) \}\s+try \{\s+place\?\.let \{ EngageHooks\.screen\(it, screen\) \}/
    );
    expect(kotlin('ClikgatePlaceViewManager.kt')).toMatch(
      /override fun setScreenName\(view: RNClikgatePlaceView, value: String\?\) \{\s+view\.setScreenName\(value\)\s+\}/
    );
    // iOS: a place is made with its screen, so another screen is another native place
    expect(swift).toMatch(
      /static func holdToScreen\(_ place: ClikgatePlaceView\) \{\s+place\.countOnlyOnItsScreen\(\)\s+\}/
    );
    expect(swift).toMatch(
      /let on = \(screen\?\.isEmpty \?\? true\) \? nil : screen\s+guard wanted != key \|\| on != self\.screen else \{ return \}/
    );
    expect(swift).toMatch(
      /let view = ClikgatePlaceView\(key: wanted, screen: on\)\s+(\/\/[^\n]*\n\s+)*EngageHooks\.keepShowing\(view\)\s+(\/\/[^\n]*\n\s+)*if on != nil \{ EngageHooks\.holdToScreen\(view\) \}/
    );
    // A place that names no screen is never held to the one the app happened to be on
    expect(swift.match(/holdToScreen\(/g)).toHaveLength(2);
    expect(swift.match(/countOnlyOnItsScreen/g)).toHaveLength(1);
    expect(read('ios', 'RNClikgatePlaceView.mm')).toContain(
      '[_container setPlace:textOf(next.placeKey) screen:textOf(next.screenName)];'
    );
  });

  it('the place says its height itself; a height JavaScript couldn’t be told is told at the next layout', () => {
    expect(hooks).toContain('ClikgateMessagesHost.onHeight(');
    expect(place).toContain('EngageHooks.onHeight(native, heard)');
    // Told only once it was sent
    expect(place).toMatch(
      /dispatcher\.dispatchEvent\(PlaceHeightEvent\([^\n]*\)\)\s+told = heightPx/
    );
    expect(place).toMatch(
      /getEventDispatcherForReactTag\(reactContext, id\) \?: return/
    );
    expect(swift).toMatch(
      /static func onHeight\(_ place: ClikgatePlaceView, _ listener: [^\n]*\) \{\s+place\.onHeight\(listener\)\s+\}/
    );
    expect(swift).toMatch(
      /if onHeight\?\(wanted, wantedMoving\) == true \{\s+told = wanted\s+\}/
    );
    const mm = read('ios', 'RNClikgatePlaceView.mm');
    expect(mm).toMatch(
      /- \(BOOL\)tellHeight:\(CGFloat\)height moving:\(BOOL\)moving\s*\{\s*if \(!_eventEmitter\) \{\s*return NO;\s*\}/
    );
    // Nothing is guessed from what the place holds or from an animation that happens to run
    for (const text of [hooks, place, swift]) {
      expect(text).not.toMatch(
        /getChildAt|childCount|inheritedAnimationDuration|restingHeight|isMoving/
      );
    }
  });

  it('a failure in JavaScript is reported by the add-on: a place’s, and a custom action’s', () => {
    expect(hooks).toMatch(
      /fun failPlace\(place: ClikgatePlaceView, reason: String\) \{\s+ClikgateMessagesHost\.fail\(place, reason\)\s+\}/
    );
    expect(hooks).toMatch(
      /fun actionFailed\(key: String\) \{\s+ClikgateMessagesHost\.actionFailed\(key\)\s+\}/
    );
    expect(place).toMatch(
      /fun takeDown\(reason: String\) \{\s+val native = place \?: return\s+EngageHooks\.failPlace\(native, reason\)\s+\}/
    );
    expect(kotlinModule).toContain(
      'override fun actionFailed(key: String) = quietly { EngageHooks.actionFailed(key) }'
    );
    expect(swift).toMatch(
      /static func failPlace\(_ place: ClikgatePlaceView, reason: String\) \{\s+place\.fail\(reason\)\s+\}/
    );
    expect(swift).toMatch(
      /static func actionFailed\(_ key: String\) \{\s+ClikgateMessages\.actionFailed\(key\)\s+\}/
    );
    // No JavaScript to run an action, or a handler that failed there: the same report
    expect(swift).toMatch(
      /if emitAction\?\(key, text\) != true \{\s+EngageHooks\.actionFailed\(key\)\s+\}/
    );
  });

  it('who wraps the add-on is said before the signing keys are given', () => {
    expect(hooks).toMatch(
      /fun wrapper\(name: String, version: String, requiresSdk: String\) \{\s+ClikgateMessagesHost\.setWrapper\(name, version, requiresSdk\)\s+\}/
    );
    expect(kotlinModule.indexOf('EngageHooks.wrapper(')).toBeGreaterThan(0);
    expect(kotlinModule.indexOf('EngageHooks.wrapper(')).toBeLessThan(
      kotlinModule.indexOf('ClikgateMessages.setSigningKeys(')
    );
    expect(swift).toMatch(
      /static func wrapper\(name: String, version: String, requiresSdk: String\) \{\s+ClikgateMessages\.setWrapper\(name: name, version: version, requiresSdk: requiresSdk\)\s+\}/
    );
    expect(swift.indexOf('EngageHooks.wrapper(')).toBeGreaterThan(0);
    expect(swift.indexOf('EngageHooks.wrapper(')).toBeLessThan(
      swift.indexOf('ClikgateMessages.configure(signingKeys:')
    );
    // The name is the one the Clikgate SDK's own wrapper goes by, with this package's version
    // and the oldest Clikgate SDK for React Native it works with
    expect(read('src', 'ClikgateMessages.ts')).toMatch(
      /wrapper: \{\s+name: 'react-native',\s+version: VERSION,\s+requiresSdk: CLIKGATE_SDK_MIN,\s+\}/
    );
  });
});

describe('a view is counted only when the person can see the message (Android)', () => {
  const place = kotlin('RNClikgatePlaceView.kt');
  const clip = kotlin('PlaceClip.kt');

  it('the native view carries what React Native lets of it be seen as its clip, before every frame', () => {
    expect(place).toMatch(
      /private val beforeDraw = ViewTreeObserver\.OnPreDrawListener \{\s+try \{\s+fitClip\(\)\s+\} catch \(t: Throwable\) \{[^}]*\}\s+true\s+\}/
    );
    expect(place).toContain(
      'viewTreeObserver.addOnPreDrawListener(beforeDraw)'
    );
    expect(place).toContain(
      'viewTreeObserver.removeOnPreDrawListener(beforeDraw)'
    );
    // Never more than the room JavaScript gave it
    expect(place).toContain(
      'seen.room(width, height, native.width, native.height)'
    );
    // Cut by every parent that hides its overflow, scroll views among them
    expect(place).toMatch(
      /if \(view is ReactOverflowView\) \{\s+val overflow = view\.overflow\s+return overflow == "hidden" \|\| overflow == "scroll"\s+\}\s+return view is ScrollView \|\| view is HorizontalScrollView/
    );
    expect(place).toMatch(
      /if \(clips\(view\)\) \{\s+view\.getLocationInWindow\(there\)\s+seen\.ancestor\(there\[0\] - here\[0\], there\[1\] - here\[1\], view\.width, view\.height, scaleX, scaleY, innerX, innerY\)\s+\}/
    );
    // Nothing cutting it is no clip at all, and the clip is set only when it changes
    expect(place).toMatch(
      /if \(!seen\.cut\) \{\s+if \(clipped\) \{\s+clipped = false\s+clipBounds = null\s+\}\s+return\s+\}/
    );
    expect(place.match(/clipBounds = /g)).toHaveLength(2);
  });

  it('a message keeps its last row and its shadow: a pixel is allowed, and edges are rounded outwards', () => {
    // The room can end one pixel short of the message (edges sit on whole pixels by position)
    expect(clip).toMatch(
      /fun room\(width: Int, height: Int, placeWidth: Int, placeHeight: Int\) \{\s+if \(placeWidth <= width \+ 1 && placeHeight <= height \+ 1\) return\s+within\(0\.0, 0\.0, width\.toDouble\(\), height\.toDouble\(\)\)\s+\}/
    );
    expect(clip).toMatch(
      /left = whole\(Math\.floor\(l\)\)\s+top = whole\(Math\.floor\(t\)\)\s+right = whole\(Math\.ceil\(r\)\)\s+bottom = whole\(Math\.ceil\(b\)\)/
    );
    // Nothing left to see is an empty clip
    expect(clip).toMatch(
      /if \(right <= left \|\| bottom <= top\) \{\s+left = 0\s+top = 0\s+right = 0\s+bottom = 0\s+\}/
    );
  });

  it('under a screen that is drawn larger or smaller, a parent is where the view’s own measure has it', () => {
    // The window's distances divided by the scale the view is drawn at; the parent's size by the
    // scale between the two
    expect(clip).toMatch(
      /val x1 = dx \/ scaleX\.toDouble\(\)\s+val y1 = dy \/ scaleY\.toDouble\(\)\s+val x2 = x1 \+ width \/ innerX\.toDouble\(\)\s+val y2 = y1 \+ height \/ innerY\.toDouble\(\)/
    );
    expect(clip).toMatch(
      /within\(minOf\(x1, x2\), minOf\(y1, y2\), maxOf\(x1, x2\), maxOf\(y1, y2\)\)/
    );
    // The view's own scale and that of every view above it, and of those below each parent
    expect(place).toMatch(
      /var scaleX = this\.scaleX\s+var scaleY = this\.scaleY\s+var upright = upright\(this\)\s+var above: ViewParent\? = parent\s+while \(above is View\) \{\s+val view: View = above\s+scaleX \*= view\.scaleX\s+scaleY \*= view\.scaleY\s+if \(!upright\(view\)\) upright = false\s+above = view\.parent\s+\}/
    );
    expect(place).toMatch(
      /innerX \*= view\.scaleX\s+innerY \*= view\.scaleY\s+above = view\.parent/
    );
    // A turned view has no upright rectangle here: the parents cut nothing while it lasts
    expect(place).toMatch(/if \(upright\) \{\s+getLocationInWindow\(here\)/);
    expect(place).toMatch(
      /fun upright\(view: View\): Boolean = view\.rotation == 0f && view\.rotationX == 0f && view\.rotationY == 0f/
    );
  });

  it('the arithmetic touches no view and is run as unit tests, which are not in the package', () => {
    expect(clip).not.toMatch(/^import /m);
    expect(clip).not.toMatch(/\bView\b|android\./);
    const tests = join(
      'android',
      'src',
      'test',
      'java',
      'com',
      'clikgate',
      'reactnative',
      'messages'
    );
    expect(readdirSync(join(ROOT, tests)).sort()).toEqual([
      'FontFilesTest.kt',
      'PlaceClipTest.kt',
      'ValuesWaitTest.kt',
    ]);
    expect(read(tests, 'PlaceClipTest.kt').match(/@Test/g)!.length).toBe(13);
    expect(read(tests, 'FontFilesTest.kt').match(/@Test/g)!.length).toBe(7);
    expect(read('android', 'build.gradle')).toContain(
      'testImplementation "junit:junit:4.13.2"'
    );
    expect(pkg.files).toContain('!android/src/test');
    // The workflow that builds the example runs them
    const workflow = readFileSync(
      join(ROOT, '..', '.github', 'workflows', 'react-native-engage.yml'),
      'utf8'
    );
    expect(workflow).toContain(
      './gradlew :clikgate_react-native-engage:testDebugUnitTest'
    );
  });
});

describe('the test tools are for Test mode', () => {
  it('JavaScript asks the Clikgate SDK which kind of key the app has, and calls clearCache only with a test key', () => {
    const mode = read('src', 'internal', 'mode.ts');
    expect(mode).toContain("const TEST_KEY = 'cg_sdk_test_';");
    expect(mode).toMatch(
      /known = key\.startsWith\(TEST_KEY\) \? 'test' : 'live';/
    );
    // Only the kind of key is kept, never the key, and nothing is said about it
    expect(mode).toContain("let known: 'test' | 'live' | undefined;");
    expect(mode.match(/^let /gm)).toHaveLength(2);
    expect(mode).not.toMatch(/say\(|console\./);
    const api = read('src', 'ClikgateMessages.ts');
    expect(api).toMatch(
      /const asked = testMode\(\)\.then\(\(test\) => \{\s+if \(test === true\) return tell\('clearCache'\);/
    );
    expect(api.match(/tell\('clearCache'\)/g)).toHaveLength(1);
    // The native side passes the call on: the mode is JavaScript's to know
    expect(kotlinModule).toContain(
      'override fun clearCache() = quietly { ClikgateMessages.clearCache() }'
    );
    expect(objcModule).toMatch(
      /- \(void\)clearCache\s*\{\s*onMain\(\^\{\s*\[\[ClikgateMessagesRN shared\] clearCache\];/
    );
  });
});

describe('the signing keys of the first configure hold for the life of the process', () => {
  it('Android: a later call can only repeat them; other keys, or none, are not taken, and the answer says so', () => {
    const keys = kotlin('SigningKeys.kt');
    expect(keys).toMatch(
      /@Synchronized\s+fun hold\(given: List<String>\): Held \{\s+val held = first\s+if \(held == null\) \{\s+if \(given\.isNotEmpty\(\)\) first = ArrayList\(given\)\s+return Held\(given, false\)\s+\}\s+return Held\(held, HashSet\(given\) != HashSet\(held\)\)\s+\}/
    );
    expect(keys.match(/first = /g)).toHaveLength(1);
    expect(kotlinModule).toContain(
      'val held = SigningKeys.hold(strings(args, "signingKeys"))'
    );
    expect(kotlinModule).toContain('val keys = held.keys');
    expect(kotlinModule).toContain('answer.putBoolean("keysKept", held.kept)');
    // The add-on is given keys in one place, and only what was held
    expect(kotlinModule.match(/setSigningKeys\(/g)).toHaveLength(1);
    expect(kotlinModule).toContain('ClikgateMessages.setSigningKeys(keys)');
    for (const file of readdirSync(join(ROOT, KOTLIN_DIR))) {
      if (file === 'ClikgateMessagesModule.kt') continue;
      expect([file, kotlin(file).includes('setSigningKeys')]).toEqual([
        file,
        false,
      ]);
    }
  });

  it('iOS: the same', () => {
    expect(swift).toMatch(
      /if let first = firstKeys \{\s+keys = first\s+kept = Set\(given\) != Set\(first\)\s+\} else \{\s+if !given\.isEmpty \{ firstKeys = given \}\s+keys = given\s+kept = false\s+\}/
    );
    expect(swift.match(/firstKeys = /g)).toHaveLength(1);
    expect(swift.match(/configure\(signingKeys:/g)).toHaveLength(1);
    expect(swift).toContain('ClikgateMessages.configure(signingKeys: keys)');
    expect(swift).toContain('"keysKept": kept');
  });
});

describe('a button’s page of the app reaches the app’s own deep link listener (iOS)', () => {
  it('the add-on hands the path to this package, which sends it to JavaScript under one event name', () => {
    expect(PATH_EVENT).toBe('ClikgateMessagesPath');
    expect(objcModule).toContain(`kPathEvent = @"${PATH_EVENT}"`);
    expect(objcModule).toContain(
      'return @[ kActionEvent, kPathEvent, kValuesEvent ];'
    );
    expect(objcModule).toMatch(/@"path" : path, @"data" : data/);
    expect(swift).toMatch(
      /if !takesPaths \{\s+takesPaths = true\s+ClikgateMessages\.onOpenPath \{ path, data in\s+ClikgateMessagesRN\.shared\.open\(path, data\)\s+\}\s+\}/
    );
    // Handed over when JavaScript listens; otherwise the add-on opens the button's fallback
    expect(swift).toMatch(
      /private func open\(_ path: String, _ data: \[String: String\]\) -> Bool \{\s+emitPath\?\(path, data\) == true\s+\}/
    );
    expect(objcModule).toMatch(
      /- \(BOOL\)emitPath:\(NSString \*\)path data:\([^)]*\)data\s*\{\s*if \(!_hasListeners\) \{\s*return NO;\s*\}/
    );
  });
});

describe('what the native code may use', () => {
  const kotlinFiles = readdirSync(join(ROOT, KOTLIN_DIR)).filter((f) =>
    f.endsWith('.kt')
  );
  const iosFiles = readdirSync(join(ROOT, 'ios'));

  it('Kotlin: the add-on, React Native and the platform, nothing else', () => {
    expect(kotlinFiles.length).toBeGreaterThanOrEqual(8);
    for (const file of kotlinFiles) {
      const imports = [...kotlin(file).matchAll(/^import (\S+)/gm)].map(
        (m) => m[1]!
      );
      for (const name of imports) {
        // The one name from the Clikgate SDK is the marker the add-on's calls for hosts ask a
        // caller to accept, in the one file that makes those calls
        const marker =
          file === 'EngageHooks.kt' &&
          name === 'com.clikgate.ClikgateInternalApi';
        expect([
          file,
          name,
          marker ||
            /^(com\.clikgate\.messages\.|com\.facebook\.react\.|android\.|java\.)/.test(
              name
            ),
        ]).toEqual([file, name, true]);
      }
    }
    // The add-on's calls for hosts are made in that one file
    for (const file of kotlinFiles) {
      expect([file, kotlin(file).includes('ClikgateMessagesHost')]).toEqual([
        file,
        file === 'EngageHooks.kt',
      ]);
    }
  });

  it('Swift: the add-on (with its calls for wrappers), Foundation and UIKit, nothing else', () => {
    const imports = [...swift.matchAll(/^(@_spi\(\w+\) )?import (\S+)/gm)]
      .map((m) => `${m[1] ?? ''}${m[2]!}`)
      .sort();
    expect(imports).toEqual([
      '@_spi(ClikgateWrapper) ClikgateMessages',
      'Foundation',
      'UIKit',
    ]);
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
        /com\.clikgate\.(?!messages\.|reactnative\.messages|ClikgateInternalApi\b)/
      );
    for (const file of iosFiles.filter((f) => f.endsWith('.swift'))) {
      const text = read('ios', file);
      expect([file, /import Clikgate\b/.test(text)]).toEqual([file, false]);
      // The only door beyond the add-on's public calls is its own one for wrappers
      expect([
        file,
        (text.match(/@_spi\([^)]*\)/g) ?? []).filter(
          (spi) => spi !== '@_spi(ClikgateWrapper)'
        ),
      ]).toEqual([file, []]);
    }
  });
});

describe('the Clikgate SDK is looked for where a bundler may find it missing', () => {
  const files = (dir: string): string[] =>
    readdirSync(join(ROOT, dir), { withFileTypes: true }).flatMap((entry) => {
      if (entry.isDirectory()) {
        return entry.name === '__tests__' ? [] : files(join(dir, entry.name));
      }
      return /\.tsx?$/.test(entry.name) ? [join(dir, entry.name)] : [];
    });

  it('every require of it is inside a try, so a bundler that lets a missing package through lets this package through, and the gate says sdk_missing', () => {
    const found: string[] = [];
    for (const file of files('src')) {
      const text = read(file);
      const call = /require\('@clikgate\/react-native'\)/g;
      for (let hit = call.exec(text); hit !== null; hit = call.exec(text)) {
        found.push(file);
        // The nearest `try {` before the call, with its block still open at the call
        const before = text.slice(0, hit.index);
        const opened = before.lastIndexOf('try {');
        expect([file, opened >= 0]).toEqual([file, true]);
        let depth = 0;
        let closed = false;
        for (const char of before.slice(opened + 'try {'.length)) {
          if (char === '{') depth++;
          if (char === '}') depth--;
          if (depth < 0) closed = true;
        }
        expect([file, closed]).toEqual([file, false]);
      }
    }
    // The gate looks at its version; the tools for Test mode ask it for the kind of key
    expect(found.sort()).toEqual(
      [
        join('src', 'internal', 'gate.ts'),
        join('src', 'internal', 'mode.ts'),
      ].sort()
    );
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
    expect(files.length).toBeGreaterThanOrEqual(19);
    const forbidden =
      /\bLinking\b|openURL|canOpenURL|openSettings|\bfetch\s*\(|XMLHttpRequest|WebSocket|sendBeacon|EventSource|https?:\/\/|\bURL\b|URLSearchParams/;
    for (const file of files) {
      const hits = read(file)
        .split('\n')
        .filter((line) => forbidden.test(line));
      expect([file, hits]).toEqual([file, []]);
    }
    // What it takes from React Native: the platform's name, the module and view registries, the
    // event emitters (the app's deep link listeners hear a page through one), a style made one
    // object, and the animation of a place's height. Nothing that leaves the app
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
      'DeviceEventEmitter',
      'Easing',
      'HostComponent',
      'NativeEventEmitter',
      'NativeSyntheticEvent',
      'Platform',
      'StyleProp',
      'StyleSheet',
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

  it('unpairing crosses the bridge with nothing in and nothing out', () => {
    expect(moduleSpec).toMatch(/^\s{2}unpair\(\): void;$/m);
    // Android: straight to the add-on's own call
    expect(kotlinModule).toContain(
      'override fun unpair() = quietly { ClikgateMessages.unpair() }'
    );
    // iOS: on the main thread, into the Swift class, which has one place for the add-on's call
    expect(objcModule).toMatch(
      /- \(void\)unpair\s*\{\s*onMain\(\^\{\s*\[\[ClikgateMessagesRN shared\] unpair\];\s*\}\);\s*\}/
    );
    expect(swift).toMatch(
      /@objc public func unpair\(\) \{\s+EngageHooks\.unpair\(\)\s+\}/
    );
    expect(swift.match(/EngageHooks\.unpair\(\)/g)).toHaveLength(1);
    expect(swift).toMatch(
      /static func unpair\(\) \{\s+ClikgateMessages\.unpair\(\)\s+\}/
    );
    // A pairing that came by a link is the add-on's own to make, after it asked the person: this
    // package has no call for it, and its JavaScript sees no link
    for (const text of [moduleSpec, kotlinModule, objcModule, swift]) {
      expect(text).not.toMatch(/pairFromLink|pair\(link|pairLink/);
    }
  });
});

describe('the app’s own variables and values', () => {
  const hub = kotlin('ValuesHub.kt');
  const wait = kotlin('ValuesWait.kt');
  const swiftHub = read('ios', 'ClikgateValuesRN.swift');
  const kotlinFiles = readdirSync(join(ROOT, KOTLIN_DIR)).filter((f) =>
    f.endsWith('.kt')
  );
  const body = (text: string, from: string, to: string) =>
    text.slice(text.indexOf(from), text.indexOf(to, text.indexOf(from)));

  it('names and descriptions are handed to the add-on’s own call, in one place per platform, and never a value', () => {
    expect(moduleSpec).toMatch(
      /^\s{2}setLocalVariables\(names: Array<string>, descriptions: Array<string>\): void;$/m
    );
    expect(
      kotlinModule.match(/ClikgateMessages\.setLocalVariables\(/g)
    ).toHaveLength(2);
    for (const file of kotlinFiles) {
      if (file === 'ClikgateMessagesModule.kt') continue;
      expect([file, kotlin(file).includes('setLocalVariables')]).toEqual([
        file,
        false,
      ]);
    }
    expect(kotlinModule).toMatch(
      /out\.add\(ClikgateLocalVariable\(name, about\?\.takeIf \{ it\.isNotEmpty\(\) \}\)\)/
    );
    expect(swift.match(/ClikgateMessages\.setLocalVariables\(/g)).toHaveLength(
      1
    );
    expect(swift).toMatch(
      /list\.append\(ClikgateLocalVariable\(name, description: about\?\.isEmpty == false \? about : nil\)\)/
    );
    expect(objcModule).toMatch(
      /- \(void\)setLocalVariables:\(NSArray \*\)names descriptions:\(NSArray \*\)descriptions\s*\{\s*onMain\(\^\{\s*\[\[ClikgateMessagesRN shared\] setLocalVariables:names descriptions:descriptions\];/
    );
  });

  it('at the start the add-on knows the names, and whether there is a function to ask, before it is given the keys', () => {
    for (const key of ['variables', 'descriptions', 'values']) {
      expect(moduleSpec).toContain(key);
      expect(kotlinModule).toContain(`"${key}"`);
    }
    for (const key of ['variables', 'descriptions']) {
      expect(swift).toContain(`args["${key}"]`);
    }
    expect(objcModule).toContain(
      '[module setValuesSource:[args[@"values"] isEqual:@YES]];'
    );
    const configure = body(
      kotlinModule,
      'override fun configure(',
      'override fun setTheme('
    );
    expect(
      configure.indexOf('ClikgateMessages.setLocalVariables(')
    ).toBeGreaterThan(0);
    expect(
      configure.indexOf('ClikgateMessages.setLocalVariables(')
    ).toBeLessThan(configure.indexOf('ClikgateMessages.setSigningKeys('));
    expect(configure).toMatch(
      /ValuesHub\.listen\(this, isBoolean\(args, "values"\) && args\.getBoolean\("values"\)\)/
    );
    expect(configure.indexOf('ValuesHub.listen(')).toBeLessThan(
      configure.indexOf('ClikgateMessages.setSigningKeys(')
    );
    expect(
      swift.indexOf('setLocalVariables(names, descriptions:')
    ).toBeGreaterThan(0);
    expect(
      swift.indexOf('setLocalVariables(names, descriptions:')
    ).toBeLessThan(swift.indexOf('ClikgateMessages.configure(signingKeys:'));
    expect(objcModule.indexOf('[module setValuesSource:')).toBeLessThan(
      objcModule.indexOf('resolve([impl configure:args]);')
    );
  });

  it('a question goes to JavaScript under one event name, with its number and the names', () => {
    expect(VALUES_EVENT).toBe('ClikgateMessagesValues');
    expect(kotlinModule).toContain(
      `const val EVENT_VALUES = "${VALUES_EVENT}"`
    );
    expect(objcModule).toContain(`kValuesEvent = @"${VALUES_EVENT}"`);
    expect(kotlinModule).toMatch(
      /event\.putInt\("ask", ask\)\s+event\.putArray\("needed", names\)\s+context\.emitDeviceEvent\(EVENT_VALUES, event\)/
    );
    expect(objcModule).toMatch(
      /sendEventWithName:kValuesEvent body:@\{ @"ask" : @\(ask\), @"needed" : needed \}/
    );
    const js = read('src', 'internal', 'values.ts');
    expect(js).toContain('said.ask');
    expect(js).toContain('said.needed');
    // With no JavaScript to send it to, the native side says so and nobody waits
    expect(kotlinModule).toMatch(
      /internal fun emitValues\(ask: Int, needed: List<String>\): Boolean \{\s+val context = reactApplicationContext\s+if \(!context\.hasActiveReactInstance\(\)\) return false/
    );
    expect(objcModule).toMatch(
      /- \(BOOL\)emitValues:\(NSInteger\)ask needed:\([^)]*\)needed\s*\{\s*if \(!_hasListeners\) \{\s*return NO;\s*\}/
    );
  });

  it('the add-on is given one function per process, by its own public call, and only once JavaScript has one', () => {
    for (const file of kotlinFiles) {
      expect([
        file,
        (kotlin(file).match(/ClikgateMessages\.onMessageValues\(/g) ?? [])
          .length,
      ]).toEqual([file, file === 'ValuesHub.kt' ? 1 : 0]);
    }
    expect(hub).toMatch(
      /if \(has && !given\) \{\s+given = true\s+true\s+\} else \{\s+false\s+\}/
    );
    expect(hub).toMatch(
      /if \(first\) ClikgateMessages\.onMessageValues\(ClikgateMessageValues \{ needed -> ask\(needed\) \}\)/
    );
    expect(hub.match(/given = true/g)).toHaveLength(1);
    for (const file of readdirSync(join(ROOT, 'ios')).filter((f) =>
      f.endsWith('.swift')
    )) {
      expect([
        file,
        (read('ios', file).match(/ClikgateMessages\.onMessageValues/g) ?? [])
          .length,
      ]).toEqual([file, file === 'ClikgateValuesRN.swift' ? 1 : 0]);
    }
    expect(swiftHub).toMatch(
      /let first = send != nil && !given\s+if first \{ given = true \}/
    );
    expect(swiftHub).toMatch(
      /if first \{\s+ClikgateMessages\.onMessageValues \{ needed, reply in\s+ClikgateValuesRN\.shared\.ask\(needed, reply\)\s+\}\s+\}/
    );
    expect(swiftHub.match(/given = true/g)).toHaveLength(1);
  });

  it('Android: the asking thread waits for JavaScript no longer than the add-on gives the app, and never on the main thread', () => {
    expect(wait).toContain('const val WAIT_MS = 300L');
    expect(wait).toMatch(
      /if \(send\(ask, needed\)\) asked\.done\.await\(waitMs, TimeUnit\.MILLISECONDS\)/
    );
    // The one wait in the whole glue, and it has a limit
    for (const file of kotlinFiles) {
      const text = kotlin(file);
      expect([file, (text.match(/\.await\(/g) ?? []).length]).toEqual([
        file,
        file === 'ValuesWait.kt' ? 1 : 0,
      ]);
      expect([
        file,
        /\.await\(\)|\.join\(|\.wait\(|\.get\(\)\s*$/m.test(text),
      ]).toEqual([file, false]);
    }
    expect(hub).toMatch(/private val wait = ValuesWait\(\)/);
    expect(hub).toMatch(
      /if \(m == null \|\| Looper\.myLooper\(\) == Looper\.getMainLooper\(\)\) return emptyMap\(\)\s+return wait\.ask\(needed\) \{ ask, names -> m\.emitValues\(ask, names\) \}/
    );
    // With no function in the JavaScript that runs now, nothing is sent and nobody waits
    expect(hub).toMatch(
      /val m = synchronized\(this\) \{ if \(present\) module\?\.get\(\) else null \}/
    );
    // The wait itself touches nothing of React Native or the platform: it is run as unit tests
    expect([...wait.matchAll(/^import (\S+)/gm)].map((m) => m[1])).toEqual([
      'java.util.concurrent.CountDownLatch',
      'java.util.concurrent.TimeUnit',
    ]);
    const tests = read(
      'android',
      'src',
      'test',
      'java',
      'com',
      'clikgate',
      'reactnative',
      'messages',
      'ValuesWaitTest.kt'
    );
    expect(tests.match(/@Test/g)!.length).toBe(17);
  });

  it('iOS: nothing waits and nothing needs the main thread; an answer goes straight to the add-on’s reply', () => {
    const answer = body(objcModule, '- (NSNumber *)answerValues:', '\n}\n');
    expect(answer).not.toContain('onMain');
    expect(answer).toMatch(
      /return @\(\[\[ClikgateValuesRN shared\] answer:\(NSInteger\)ask values:values\]\);/
    );
    const source = body(objcModule, '- (void)setValuesSource:', '\n}\n');
    expect(source).not.toContain('onMain');
    expect(source).toContain('__weak RNClikgateMessages *weakSelf = self;');
    expect(source).toContain('return [weakSelf emitValues:ask needed:needed];');
    expect(swiftHub).not.toMatch(
      /@MainActor|DispatchQueue|DispatchSemaphore|\.wait\(|Task\b|asyncAfter|sleep/
    );
    expect(
      [...swiftHub.matchAll(/^(@_spi\(\w+\) )?import (\S+)/gm)].map((m) => m[2])
    ).toEqual(['ClikgateMessages', 'Foundation']);
    // More open questions than the add-on can still be waiting for: the oldest is answered with nothing
    expect(swiftHub).toMatch(
      /if waiting\.count >= Self\.mostWaiting, let first = waiting\.keys\.min\(\) \{\s+oldest = waiting\.removeValue\(forKey: first\)\s+\}/
    );
  });

  it('an answer is read for the names that were asked and for text only, while the question is open, on both platforms', () => {
    expect(moduleSpec).toMatch(
      /^\s{2}answerValues\(ask: number, values: UnsafeObject\): boolean;$/m
    );
    expect(hub).toMatch(
      /for \(name in needed\) \{\s+if \(values\.hasKey\(name\) && values\.getType\(name\) == ReadableType\.String\) out\[name\] = values\.getString\(name\)\s+\}/
    );
    expect(wait).toMatch(
      /val asked = synchronized\(lock\) \{ waiting\[ask\] \} \?: return false/
    );
    expect(wait).toMatch(
      /if \(waiting\[ask\] !== asked\) return false\s+waiting\.remove\(ask\)\s+asked\.given = given/
    );
    // What the asking thread takes is taken out of here in the same step
    expect(wait).toMatch(
      /waiting\.remove\(ask\)\s+val given = asked\.given\s+asked\.given = null\s+return given \?: emptyMap\(\)/
    );
    expect(kotlinModule).toMatch(
      /override fun answerValues\(ask: Double, values: ReadableMap\): Boolean = try \{\s+ask >= 1\.0 && ask <= Int\.MAX_VALUE && ValuesHub\.answer\(ask\.toInt\(\), values\)\s+\} catch \(t: Throwable\) \{\s+false\s+\}/
    );
    expect(swiftHub).toMatch(
      /let asked = waiting\.removeValue\(forKey: ask\)\s+lock\.unlock\(\)\s+guard let asked = asked else \{ return false \}\s+var out: \[String: String\?\] = \[:\]\s+for name in asked\.needed \{\s+if let text = values\[name\] as\? String \{ out\[name\] = text \}\s+\}\s+asked\.reply\(out\)/
    );
    expect(objcModule).toMatch(
      /if \(!\(ask >= 1 && ask <= INT32_MAX\) \|\| !\[values isKindOfClass:NSDictionary\.class\]\) \{\s+return @NO;/
    );
  });

  it('when a run of the JavaScript ends, its open questions are answered with nothing at once', () => {
    expect(kotlinModule).toMatch(
      /override fun invalidate\(\) \{[\s\S]{0,160}ValuesHub\.detach\(this\)[\s\S]{0,200}super\.invalidate\(\)/
    );
    expect(hub).toMatch(
      /fun detach\(m: ClikgateMessagesModule\) \{\s+synchronized\(this\) \{\s+if \(module\?\.get\(\) !== m\) return\s+module = null\s+present = false\s+\}\s+wait\.release\(\)\s+\}/
    );
    expect(hub).toMatch(/if \(!has\) wait\.release\(\)/);
    expect(objcModule).toMatch(
      /- \(void\)invalidate\s*\{[\s\S]{0,400}\[\[ClikgateValuesRN shared\] forget:leaving\];[\s\S]{0,200}\[super invalidate\];/
    );
    expect(swiftHub).toMatch(
      /public func forget\(_ module: AnyObject\) \{\s+lock\.lock\(\)\s+guard listener === module else \{ return lock\.unlock\(\) \}\s+listener = nil\s+send = nil\s+let open = takeAll\(\)\s+lock\.unlock\(\)\s+for asked in open \{ asked\.reply\(\[:\]\) \}\s+\}/
    );
  });

  it('a value is passed on and nothing else: nothing in the glue stores one, writes one or sends one anywhere', () => {
    const files: Array<[string, string]> = [
      ['ValuesHub.kt', hub],
      ['ValuesWait.kt', wait],
      ['ClikgateValuesRN.swift', swiftHub],
    ];
    const forbidden =
      /SharedPreferences|UserDefaults|Keychain|NSCoder|Parcel|Bundle\(|\.write|ObjectOutputStream|NotificationCenter|emitDeviceEvent|sendEventWithName|toString\(\)|description\b|String\(describing|debugDescription|Throwable\(|Exception\(|fatalError|assert\(|precondition/;
    for (const [name, text] of files) {
      const hits = text
        .split('\n')
        .filter((line) => !/^\s*(\/\/|\/\*|\*)/.test(line))
        .filter((line) => forbidden.test(line));
      expect([name, hits]).toEqual([name, []]);
    }
    // The only things sent to JavaScript about values are a question's number and the names
    expect(kotlinModule.match(/EVENT_VALUES/g)).toHaveLength(2);
    expect(objcModule.match(/kValuesEvent/g)).toHaveLength(3);
    // The stand-in the iOS glue is type-checked against declares the add-on's two calls as it has them
    const standIn = read(
      'scripts',
      'ios-addon-standin',
      'ClikgateMessagesStandIn.swift'
    );
    expect(standIn).toMatch(
      /public static func setLocalVariables\(_ variables: \[ClikgateLocalVariable\]\) \{\}/
    );
    expect(standIn).toMatch(
      /public static func onMessageValues\(\s+_ values: @escaping @Sendable \(_ needed: \[String\], _ reply: @escaping @Sendable \(\[String: String\?\]\) -> Void\) -> Void\s+\) \{\}/
    );
  });
});

describe('the native packages this bridge is built on', () => {
  it('Gradle asks for the release line of the add-on the pod carries', () => {
    const gradle = read('android', 'build.gradle');
    const version =
      /findProperty\("clikgate\.engageVersion"\) \?: "(\d+)\.(\d+)\.(\d+)"/.exec(
        gradle
      )!;
    expect(gradle).toContain(
      'implementation "com.clikgate:clikgate-engage:${clikgateEngageVersion}"'
    );
    // CocoaPods: the add-on is bundled in this package's pod (scripts/bundle_ios_sdk.py writes ios/BundledSDK)
    expect(read('ios', 'BundledSDK', 'VERSION')).toMatch(
      new RegExp(
        `^ClikgateEngage ${version[1]}\\.${version[2]}\\.${version[3]}\\n`
      )
    );
    const podspec = read('clikgate-react-native-engage.podspec');
    expect(podspec).not.toContain('s.dependency "ClikgateEngage"');
    expect(podspec).toContain('s.dependency "clikgate-react-native"');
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
