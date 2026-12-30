require "json"

package = JSON.parse(File.read(File.join(__dir__, "package.json")))

# iOS side of @clikgate/react-native-engage-guidance: one TurboModule over the native guidance add-on, which reads and
# draws tooltips, coach marks and spotlights. Nothing here draws. The guidance add-on is part of this pod:
# its sources are in ios/BundledSDK (an exact copy, at the version in ios/BundledSDK/VERSION), compiled into this
# pod's module on the Clikgate Engage add-on that @clikgate/react-native-engage's pod carries. It is always that
# add-on's version, so this pod depends on exactly the same version of @clikgate/react-native-engage.
Pod::Spec.new do |s|
  s.name         = "clikgate-react-native-engage-guidance"
  s.module_name  = "ClikgateReactNativeEngageGuidance"
  s.version      = package["version"]
  s.summary      = "Tooltips, coach marks and spotlights for Clikgate Engage for React Native (iOS), drawn by the native add-on."
  s.homepage     = "https://clikgate.com"
  s.license      = { :type => 'Apache-2.0', :file => 'LICENSE' }
  s.authors      = { "Clikgate" => "dev@clikgate.com" }

  s.platforms    = { :ios => min_ios_version_supported }
  s.source       = { :git => "https://github.com/clikgate/clikgate-mobile-sdk.git", :tag => "react-native-engage-guidance-v#{s.version}" }

  s.source_files = "ios/**/*.{h,m,mm,swift}"
  s.private_header_files = "ios/**/*.h"
  s.swift_version = "5.9"

  s.dependency "clikgate-react-native-engage", "3.1.0"

  s.frameworks = "Foundation", "UIKit", "CoreGraphics", "QuartzCore"

  # CLIKGATE_BUNDLED_SDK: the glue doesn't import the guidance add-on, which is in this module. Release builds optimise
  # for size, as the add-on's own pod does. Set before install_modules_dependencies, which adds to these settings.
  s.pod_target_xcconfig = {
    "DEFINES_MODULE" => "YES",
    "SWIFT_ACTIVE_COMPILATION_CONDITIONS" => "$(inherited) CLIKGATE_BUNDLED_SDK",
    "SWIFT_OPTIMIZATION_LEVEL[config=Release]" => "-Osize",
  }

  install_modules_dependencies(s)
end
