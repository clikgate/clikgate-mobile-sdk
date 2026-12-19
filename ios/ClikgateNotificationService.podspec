Pod::Spec.new do |s|
  s.name             = 'ClikgateNotificationService'
  # Always the Clikgate pod's version: it ships in the same release zip (scripts/check_cli_sdk_versions.mjs checks it)
  s.version          = '2.2.0'
  s.summary          = 'Shows the image of pushes Clikgate sends for your flows, from a Notification Service Extension.'
  s.description      = <<-DESC
    For the app's Notification Service Extension: make its principal class a subclass of
    ClikgateNotificationService, or call ClikgateNotificationService.attachImage(to:completion:) from your own.
    Pushes Clikgate sends for flows then show their image; every other push is shown as it came. Stands alone:
    it doesn't need the Clikgate SDK, sends nothing and stores nothing. No third-party dependencies.
  DESC
  s.homepage         = 'https://clikgate.com'
  s.license          = { :type => 'Apache-2.0', :file => 'LICENSE' }
  s.author           = { 'Clikgate' => 'dev@clikgate.com' }
  s.source           = { :http => "https://github.com/clikgate/clikgate-mobile-sdk/releases/download/ios-v#{s.version}/Clikgate-ios-#{s.version}.zip" }

  s.ios.deployment_target = '13.0'
  s.swift_versions   = ['5.9', '5.10', '6.0']
  s.module_name      = 'ClikgateNotificationService'
  s.static_framework = false

  s.source_files     = 'Sources/ClikgateNotificationService/**/*.swift'
  s.frameworks       = 'Foundation', 'UserNotifications'

  s.pod_target_xcconfig = {
    'SWIFT_OPTIMIZATION_LEVEL[config=Release]' => '-Osize',
    'APPLICATION_EXTENSION_API_ONLY' => 'YES',
  }
end
