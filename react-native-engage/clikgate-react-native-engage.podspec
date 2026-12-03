require "json"

package = JSON.parse(File.read(File.join(__dir__, "package.json")))

# iOS side of @clikgate/react-native-engage: a TurboModule and the Fabric view of a place over the
# native Clikgate Engage add-on (pod `ClikgateEngage`, module `ClikgateMessages`), which checks,
# lays out and draws every in-app message. Nothing here draws. The add-on brings the Clikgate SDK
# (pod `Clikgate`) at a version it works with; CocoaPods refuses to install a pair that doesn't fit.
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

  s.dependency "ClikgateEngage", "~> 1.0.0"

  install_modules_dependencies(s)
end
