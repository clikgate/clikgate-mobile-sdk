require "json"

package = JSON.parse(File.read(File.join(__dir__, "package.json")))

# iOS side of @clikgate/react-native-engage-blocks: one TurboModule over the native blocks add-on (pod
# `ClikgateEngageBlocks`), which reads and draws the Question and Reveal blocks of in-app messages. Nothing here
# draws. The add-on is always the version of the Clikgate Engage pod that @clikgate/react-native-engage uses, and
# depends on exactly that version.
Pod::Spec.new do |s|
  s.name         = "clikgate-react-native-engage-blocks"
  s.module_name  = "ClikgateReactNativeEngageBlocks"
  s.version      = package["version"]
  s.summary      = "Question and Reveal blocks for Clikgate Engage for React Native (iOS), drawn by the native add-on."
  s.homepage     = "https://clikgate.com"
  s.license      = { :type => 'Apache-2.0', :file => 'LICENSE' }
  s.authors      = { "Clikgate" => "dev@clikgate.com" }

  s.platforms    = { :ios => min_ios_version_supported }
  s.source       = { :git => "https://github.com/clikgate/clikgate-mobile-sdk.git", :tag => "react-native-engage-blocks-v#{s.version}" }

  s.source_files = "ios/**/*.{h,m,mm,swift}"
  s.private_header_files = "ios/**/*.h"
  s.swift_version = "5.9"

  s.dependency "ClikgateEngageBlocks", "1.0.0"

  install_modules_dependencies(s)
end
