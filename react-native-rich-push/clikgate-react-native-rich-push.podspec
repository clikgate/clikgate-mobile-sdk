require "json"

package = JSON.parse(File.read(File.join(__dir__, "package.json")))

# iOS side of @clikgate/react-native-rich-push: one TurboModule over the native rich push add-on's app part. Nothing
# here draws: the designs are drawn by the add-on's notification service and content extensions, which the app adds
# as extension targets of its own (README, "iOS notification extensions"). The add-on's app part is part of this pod: its sources are in
# ios/BundledSDK (an exact copy, at the version in ios/BundledSDK/VERSION), compiled into this pod's module.
Pod::Spec.new do |s|
  s.name         = "clikgate-react-native-rich-push"
  s.module_name  = "ClikgateReactNativeRichPush"
  s.version      = package["version"]
  s.summary      = "Rich push designs for the Clikgate SDK for React Native (iOS), drawn by the native add-on."
  s.homepage     = "https://clikgate.com"
  s.license      = { :type => 'Apache-2.0', :file => 'LICENSE' }
  s.authors      = { "Clikgate" => "dev@clikgate.com" }

  s.platforms    = { :ios => min_ios_version_supported }
  s.source       = { :git => "https://github.com/clikgate/clikgate-mobile-sdk.git", :tag => "react-native-rich-push-v#{s.version}" }

  s.source_files = "ios/**/*.{h,m,mm,swift}"
  s.private_header_files = "ios/**/*.h"
  s.swift_version = "5.9"

  s.dependency "clikgate-react-native-engage", "3.2.0"

  s.frameworks = "Foundation", "UIKit", "UserNotifications"

  # CLIKGATE_BUNDLED_SDK: the glue doesn't import the add-on, which is in this module. Release builds optimise for
  # size, as the add-on's own pod does. Set before install_modules_dependencies, which adds to these settings.
  s.pod_target_xcconfig = {
    "DEFINES_MODULE" => "YES",
    "SWIFT_ACTIVE_COMPILATION_CONDITIONS" => "$(inherited) CLIKGATE_BUNDLED_SDK",
    "SWIFT_OPTIMIZATION_LEVEL[config=Release]" => "-Osize",
  }

  install_modules_dependencies(s)
end
