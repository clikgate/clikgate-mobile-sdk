require "json"

package = JSON.parse(File.read(File.join(__dir__, "package.json")))

# iOS side of @clikgate/react-native-engage: a TurboModule and the Fabric view of a place over the
# native Clikgate Engage add-on, which checks, lays out and draws every in-app message. Nothing here
# draws. The add-on is part of this pod: its sources are in ios/BundledSDK (an exact copy of the
# add-on's sources, at the version in ios/BundledSDK/VERSION) and are compiled into this pod's module,
# `ClikgateReactNativeEngage`. It uses the Clikgate iOS SDK that @clikgate/react-native's pod carries,
# at the versions below; CocoaPods refuses to install a pair that doesn't fit.
Pod::Spec.new do |s|
  s.name         = "clikgate-react-native-engage"
  s.module_name  = "ClikgateReactNativeEngage"
  s.version      = package["version"]
  s.summary      = "Clikgate Engage for React Native (iOS): in-app messages drawn by the native Clikgate Engage add-on."
  s.homepage     = "https://clikgate.com"
  s.license      = { :type => 'Apache-2.0', :file => 'LICENSE' }
  s.authors      = { "Clikgate" => "dev@clikgate.com" }

  s.platforms    = { :ios => min_ios_version_supported }
  s.source       = { :git => "https://github.com/clikgate/clikgate-mobile-sdk.git", :tag => "react-native-engage-v#{s.version}" }

  s.source_files = "ios/**/*.{h,m,mm,swift}"
  s.private_header_files = "ios/**/*.h"
  s.swift_version = "5.9"

  s.dependency "clikgate-react-native", ">= 2.2.0", "< 3.0"

  s.resource_bundles = { "ClikgateReactNativeEngage_SDKPrivacy" => ["ios/BundledSDK/ClikgateMessages/Resources/PrivacyInfo.xcprivacy"] }
  s.frameworks       = "Foundation", "UIKit", "CoreGraphics", "CoreText", "ImageIO", "QuartzCore", "CryptoKit", "SafariServices"

  # CLIKGATE_BUNDLED_SDK: the glue doesn't import the add-on, which is in this module. Release builds optimise for
  # size, as the add-on's own pod does. Set before install_modules_dependencies, which adds to these settings.
  s.pod_target_xcconfig = {
    "DEFINES_MODULE" => "YES",
    "SWIFT_ACTIVE_COMPILATION_CONDITIONS" => "$(inherited) CLIKGATE_BUNDLED_SDK",
    "SWIFT_OPTIMIZATION_LEVEL[config=Release]" => "-Osize",
  }

  install_modules_dependencies(s)
end
