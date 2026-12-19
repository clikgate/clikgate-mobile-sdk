require "json"

package = JSON.parse(File.read(File.join(__dir__, "package.json")))

# iOS side of @clikgate/react-native: a TurboModule over the native Clikgate iOS SDK. The SDK is part of
# this pod: its sources are in ios/BundledSDK (an exact copy of the SDK's ios/Sources, at the version in
# ios/BundledSDK/VERSION) and are compiled into this pod's module, `ClikgateReactNative`. An app gets the
# iOS SDK the package was released with, and nothing else is fetched.
Pod::Spec.new do |s|
  s.name         = "clikgate-react-native"
  s.module_name  = "ClikgateReactNative"
  s.version      = package["version"]
  s.summary      = "Clikgate deep linking, install attribution, referrals, uninstall tracking and Engage for React Native (iOS)."
  s.homepage     = "https://clikgate.com"
  s.license      = { :type => 'Apache-2.0', :file => 'LICENSE' }
  s.authors      = { "Clikgate" => "dev@clikgate.com" }

  s.platforms    = { :ios => min_ios_version_supported }
  s.source       = { :git => "https://github.com/clikgate/clikgate-mobile-sdk.git", :tag => "react-native-v#{s.version}" }

  s.source_files = "ios/**/*.{h,m,mm,swift}"
  s.private_header_files = "ios/**/*.h"
  s.swift_version = "5.9"

  s.resource_bundles = { "ClikgateReactNative_SDKPrivacy" => ["ios/BundledSDK/Clikgate/Resources/PrivacyInfo.xcprivacy"] }
  s.frameworks       = "Foundation", "UIKit", "Security", "StoreKit", "CryptoKit", "SafariServices", "UserNotifications"
  s.weak_frameworks  = "AdServices", "AdAttributionKit", "AppTrackingTransparency", "DeviceCheck"

  # CLIKGATE_BUNDLED_SDK: the bridge doesn't import the SDK, which is in this module. CLIKGATE_POD_SINGLE_MODULE:
  # the SDK's Engage helpers don't import its core, as in the Clikgate pod. Release builds optimise for size, as
  # the SDK's own pod does. Set before install_modules_dependencies, which adds to these settings.
  s.pod_target_xcconfig = {
    "DEFINES_MODULE" => "YES",
    "SWIFT_ACTIVE_COMPILATION_CONDITIONS" => "$(inherited) CLIKGATE_BUNDLED_SDK CLIKGATE_POD_SINGLE_MODULE",
    "SWIFT_OPTIMIZATION_LEVEL[config=Release]" => "-Osize",
  }

  install_modules_dependencies(s)
end
