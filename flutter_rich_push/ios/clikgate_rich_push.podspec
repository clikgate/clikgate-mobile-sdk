#
# iOS side of the clikgate_rich_push plugin: a bridge over the native rich push add-on's app part.
#
# With CocoaPods the add-on's app part is part of this pod: its sources are in BundledSDK/ (an exact copy, at the
# version in BundledSDK/VERSION), compiled into this pod's module. The designs are drawn by the add-on's notification
# service and content extensions, which the app adds as extension targets of its own (README, "iOS notification extensions").
#
Pod::Spec.new do |s|
  s.name             = 'clikgate_rich_push'
  s.version          = '1.0.0'
  s.summary          = 'Clikgate rich push designs for Flutter (iOS), drawn by the native add-on.'
  s.description      = <<-DESC
The iOS side of the clikgate_rich_push Flutter plugin. It installs the native rich push add-on's app part and
passes it pushes and button taps. No design logic lives here.
                       DESC
  s.homepage         = 'https://clikgate.com'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'Clikgate' => 'dev@clikgate.com' }
  s.source           = { :path => '.' }
  s.source_files     = 'clikgate_rich_push/Sources/clikgate_rich_push/**/*.swift', 'BundledSDK/**/*.swift'
  s.dependency 'Flutter'
  s.dependency 'clikgate_flutter'
  s.platform = :ios, '13.0'
  s.frameworks = 'Foundation', 'UIKit', 'UserNotifications'

  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386',
    'SWIFT_ACTIVE_COMPILATION_CONDITIONS' => '$(inherited) CLIKGATE_BUNDLED_SDK',
    'SWIFT_OPTIMIZATION_LEVEL[config=Release]' => '-Osize',
  }
  s.swift_version = '5.9'
end
