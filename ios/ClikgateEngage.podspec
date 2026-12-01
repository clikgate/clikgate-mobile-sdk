Pod::Spec.new do |s|
  s.name             = 'ClikgateEngage'
  s.version          = '1.0.0'
  s.summary          = 'Clikgate Engage: in-app messages for apps that use the Clikgate iOS SDK.'
  s.description      = <<-DESC
    An add-on to the Clikgate SDK: in-app messages your marketing team creates in Clikgate, drawn natively
    by the app in its own font and colours. Inline banners, cards and carousels in named places, and bottom
    sheets, dialogs and full-screen messages over the app. Every message carries your organisation's own
    signature. Needs the Clikgate SDK (`pod 'Clikgate'`). No third-party dependencies.
  DESC
  s.homepage         = 'https://clikgate.com'
  s.license          = { :type => 'Apache-2.0', :file => 'LICENSE' }
  s.author           = { 'Clikgate' => 'dev@clikgate.com' }
  # As for the Clikgate pod, releases ship a zip of the ios/ directory's add-on files (built and attached to the
  # `ios-engage-v<version>` GitHub release by .github/workflows/ios.yml).
  s.source           = { :http => "https://github.com/clikgate/clikgate-mobile-sdk/releases/download/ios-engage-v#{s.version}/ClikgateEngage-ios-#{s.version}.zip" }

  s.ios.deployment_target = '13.0'
  s.swift_versions   = ['5.9', '5.10', '6.0']
  # Apps `import ClikgateMessages`, with CocoaPods and with Swift Package Manager alike. (The Engage helpers for
  # referrals, leaderboards and codes are part of the Clikgate SDK itself.)
  s.module_name      = 'ClikgateMessages'
  s.static_framework = false

  # The Clikgate SDK versions this add-on works with. The add-on checks the installed version again when it starts,
  # and stays off (one line in the log, no crash) when it isn't one of them.
  s.dependency 'Clikgate', '>= 2.1.8', '< 3.0'

  s.source_files     = 'Sources/ClikgateMessages/**/*.swift'
  s.resource_bundles = { 'ClikgateMessages_Privacy' => ['Sources/ClikgateMessages/Resources/PrivacyInfo.xcprivacy'] }
  s.frameworks       = 'Foundation', 'UIKit', 'CoreGraphics', 'CoreText', 'ImageIO', 'QuartzCore', 'CryptoKit', 'SafariServices'

  # Release builds of the pod optimise for size (budget, measured on its own: < 520 KB).
  s.pod_target_xcconfig = {
    'SWIFT_OPTIMIZATION_LEVEL[config=Release]' => '-Osize',
  }
end
