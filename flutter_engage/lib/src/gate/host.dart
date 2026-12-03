import 'package:flutter/services.dart';

/// What the phone itself says about the app. None of it comes from Clikgate or from the network.
class HostFacts {
  const HostFacts({
    required this.platform,
    required this.identifier,
    required this.durable,
    required this.cache,
    this.lowMemory = false,
    this.model = '',
    this.system = '',
    this.name = '',
    this.version = '',
  });

  /// `android` or `ios`.
  final String platform;

  /// The app's own package name or bundle ID, as the system knows it. A signed message names the apps it is for
  /// by this.
  final String identifier;

  /// A folder of the app's that the system never empties and (on Android) never backs up: what must outlive a
  /// cleared cache is kept here.
  final String durable;

  /// The app's cache folder: images are kept here, and the system may empty it.
  final String cache;

  /// A phone with little memory: images get a smaller share of it.
  final bool lowMemory;

  /// The phone's model and system version, for the details that go with a preview's picture.
  final String model;
  final String system;

  /// The app's own name as the phone shows it, for the question asked before the phone is paired.
  final String name;

  /// The app's own version (`2.4.1`), for messages meant for some versions of the app only.
  final String version;
}

/// How a web page is opened. (A page of the app, or a link on the app's own scheme, never goes through the
/// system: it is handed to the app's own handler, inside the app.)
enum OpenHow {
  /// An `https` page in the in-app browser.
  inApp,

  /// An `https` page in the phone's browser.
  browser,
}

/// The few things only native code can do for the add-on. The real one talks to the add-on's own small native
/// side; tests give a fake. Every answer is the safe one when the native side isn't there.
abstract class HostPlatform {
  /// Null when the native side can't be reached: the add-on then stays asleep.
  Future<HostFacts?> facts();

  /// Free space on the phone in bytes; -1 when it can't be told.
  Future<int> freeBytes();

  /// 0: no network. 1: a metered one (mobile data). 2: one that isn't (Wi-Fi).
  Future<int> network();

  /// True when a link on [scheme] is the app's own (the app itself handles it).
  Future<bool> ownsScheme(String scheme);

  /// Opens the `https` page [address], which has passed the action check, in the way [how] says. True when
  /// something opened it.
  Future<bool> open(OpenHow how, String address);

  /// How far east of UTC the time zone [zone] (`Africa/Lagos`) is at [atMs] (milliseconds since 1970), in
  /// seconds; null when the phone doesn't know the zone.
  Future<int?> zoneOffset(String zone, int atMs);

  /// Writes [line] to the phone's own log (the one line that says why the add-on didn't start, or paused).
  Future<void> log(String line);
}

/// [HostPlatform] over the add-on's own platform channel.
class ChannelHost implements HostPlatform {
  const ChannelHost();

  static const MethodChannel _channel = MethodChannel('com.clikgate/engage_messages');

  static Future<T?> _ask<T>(String method, [Object? arguments]) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } catch (_) {
      // No native side (another platform, a background isolate), or it refused: the caller's safe answer
      return null;
    }
  }

  @override
  Future<HostFacts?> facts() async {
    final map = await _ask<Map<Object?, Object?>>('facts');
    if (map == null) return null;
    final platform = map['platform'];
    final identifier = map['identifier'];
    final durable = map['durable'];
    final cache = map['cache'];
    if (platform is! String || identifier is! String || durable is! String || cache is! String) return null;
    if (identifier.isEmpty || durable.isEmpty || cache.isEmpty) return null;
    final model = map['model'];
    final system = map['system'];
    return HostFacts(
      platform: platform,
      identifier: identifier,
      durable: durable,
      cache: cache,
      lowMemory: map['lowMemory'] == true,
      model: model is String ? model : '',
      system: system is String ? system : '',
      name: map['name'] is String ? map['name'] as String : '',
      version: map['version'] is String ? map['version'] as String : '',
    );
  }

  @override
  Future<int> freeBytes() async => await _ask<int>('freeBytes') ?? -1;

  @override
  Future<int> network() async => await _ask<int>('network') ?? 0;

  @override
  Future<bool> ownsScheme(String scheme) async => await _ask<bool>('ownsScheme', scheme) ?? false;

  @override
  Future<bool> open(OpenHow how, String address) async =>
      await _ask<bool>('open', <String, Object?>{'how': how == OpenHow.inApp ? 1 : 2, 'address': address})
          // An answer that never comes (the phone was busy presenting something else) is "not opened"
          .timeout(const Duration(seconds: 5), onTimeout: () => false) ??
      false;

  @override
  Future<int?> zoneOffset(String zone, int atMs) =>
      _ask<int>('zoneOffset', <String, Object?>{'zone': zone, 'at': atMs});

  @override
  Future<void> log(String line) => _ask<void>('log', line);
}
