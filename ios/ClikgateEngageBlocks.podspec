Pod::Spec.new do |s|
  s.name             = 'ClikgateEngageBlocks'
  s.version          = '1.1.0'
  s.summary          = 'Question and Reveal blocks for the in-app messages of Clikgate Engage.'
  s.description      = <<-DESC
    An add-on to Clikgate Engage: in-app messages that ask a short question (choices, a rating or a short
    answer) or reveal a reward with a tap. Call `ClikgateEngageBlocks.install()` once; messages with these
    blocks are only sent to apps that have it. Needs Clikgate Engage of the same version
    (`pod 'ClikgateEngage'`). No third-party dependencies.
  DESC
  s.homepage         = 'https://clikgate.com'
  s.license          = { :type => 'Apache-2.0', :file => 'LICENSE' }
  s.author           = { 'Clikgate' => 'dev@clikgate.com' }
  # Released with Clikgate Engage, from the same `ios-engage-v<version>` GitHub release.
  s.source           = { :http => "https://github.com/clikgate/clikgate-mobile-sdk/releases/download/ios-engage-v#{s.version}/ClikgateEngageBlocks-ios-#{s.version}.zip" }

  s.ios.deployment_target = '13.0'
  s.swift_versions   = ['5.9', '5.10', '6.0']
  s.module_name      = 'ClikgateEngageBlocks'
  s.static_framework = false

  # Always the same version as Clikgate Engage: `install()` returns false with any other.
  s.dependency 'ClikgateEngage', s.version.to_s

  s.source_files     = 'Sources/ClikgateEngageBlocks/**/*.swift'
  s.frameworks       = 'Foundation', 'UIKit', 'CoreGraphics', 'QuartzCore'

  # Release builds of the pod optimise for size (budget, measured on its own: < 80 KB).
  s.pod_target_xcconfig = {
    'SWIFT_OPTIMIZATION_LEVEL[config=Release]' => '-Osize',
  }
end
