#
# iOS side of the clikgate_flutter plugin: a bridge over the native Clikgate iOS SDK.
#
# With CocoaPods the native SDK is part of this pod: its sources are in BundledSDK/ (an exact copy of the SDK's
# ios/Sources, at the version in BundledSDK/VERSION) and are compiled into this pod's module, so an app gets the
# iOS SDK the plugin was released with and nothing else is fetched. Native code of the app that calls the SDK
# imports `clikgate_flutter`. With Swift Package Manager, clikgate_flutter/Package.swift depends on the Clikgate
# Swift package instead.
#
Pod::Spec.new do |s|
  s.name             = 'clikgate_flutter'
  s.version          = '2.2.0'
  s.summary          = 'Clikgate deep linking, install attribution, referrals and uninstall tracking for Flutter (iOS).'
  s.description      = <<-DESC
Flutter plugin bridging to the Clikgate iOS SDK: Universal Links, deferred deep links,
attribution, events, referrals and push-token registration for uninstall tracking.
                       DESC
  s.homepage         = 'https://clikgate.com'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'Clikgate' => 'dev@clikgate.com' }
  s.source           = { :path => '.' }
  s.source_files     = 'clikgate_flutter/Sources/clikgate_flutter/**/*.swift', 'BundledSDK/**/*.swift'
  s.resource_bundles = {
    'clikgate_flutter_privacy' => ['clikgate_flutter/Sources/clikgate_flutter/PrivacyInfo.xcprivacy'],
    'clikgate_flutter_sdk_privacy' => ['BundledSDK/Clikgate/Resources/PrivacyInfo.xcprivacy'],
  }
  s.dependency 'Flutter'
  s.platform = :ios, '13.0'
  s.frameworks      = 'Foundation', 'UIKit', 'Security', 'StoreKit', 'CryptoKit', 'SafariServices', 'UserNotifications'
  s.weak_frameworks = 'AdServices', 'AdAttributionKit', 'AppTrackingTransparency', 'DeviceCheck'

  # CLIKGATE_BUNDLED_SDK: the bridge doesn't import the SDK, which is in this module. CLIKGATE_POD_SINGLE_MODULE: the
  # SDK's Engage helpers don't import its core, as in the Clikgate pod. Release builds optimise for size, as the SDK's
  # own pod does. Flutter.framework does not contain a i386 slice.
  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386',
    'SWIFT_ACTIVE_COMPILATION_CONDITIONS' => '$(inherited) CLIKGATE_BUNDLED_SDK CLIKGATE_POD_SINGLE_MODULE',
    'SWIFT_OPTIMIZATION_LEVEL[config=Release]' => '-Osize',
  }
  s.swift_version = '5.9'
end
