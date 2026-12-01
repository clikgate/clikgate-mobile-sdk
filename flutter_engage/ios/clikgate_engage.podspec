#
# iOS side of the clikgate_engage plugin: the few things only native code can tell the add-on or do for it
# (the app's bundle ID and folders, free space, the kind of network, opening an address). Everything else of
# the add-on is Dart.
#
Pod::Spec.new do |s|
  s.name             = 'clikgate_engage'
  s.version          = '3.0.0'
  s.summary          = 'Clikgate Engage for Flutter (iOS side): in-app messages drawn with Flutter widgets.'
  s.description      = <<-DESC
The iOS side of the clikgate_engage Flutter plugin. It tells the Dart add-on what the app is to the phone
and opens addresses the add-on has already checked. No message logic lives here.
                       DESC
  s.homepage         = 'https://clikgate.com'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'Clikgate' => 'dev@clikgate.com' }
  s.source           = { :path => '.' }
  s.source_files     = 'clikgate_engage/Sources/clikgate_engage/**/*.swift'
  s.resource_bundles = { 'clikgate_engage_privacy' => ['clikgate_engage/Sources/clikgate_engage/PrivacyInfo.xcprivacy'] }
  s.dependency 'Flutter'
  s.frameworks = 'Network', 'SafariServices'
  s.platform = :ios, '13.0'

  # Flutter.framework does not contain a i386 slice.
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES', 'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386' }
  s.swift_version = '5.9'
end
