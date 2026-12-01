#import "RNClikgateOverlayHostView.h"

#import <react/renderer/components/RNClikgateMessagesSpec/ComponentDescriptors.h>
#import <react/renderer/components/RNClikgateMessagesSpec/EventEmitters.h>
#import <react/renderer/components/RNClikgateMessagesSpec/Props.h>
#import <react/renderer/components/RNClikgateMessagesSpec/RCTComponentViewHelpers.h>

#if __has_include(<ClikgateReactNativeEngage/ClikgateReactNativeEngage-Swift.h>)
#import <ClikgateReactNativeEngage/ClikgateReactNativeEngage-Swift.h>
#else
#import "ClikgateReactNativeEngage-Swift.h"
#endif

using namespace facebook::react;

@implementation RNClikgateOverlayHostView

+ (ComponentDescriptorProvider)componentDescriptorProvider
{
  return concreteComponentDescriptorProvider<ClikgateOverlayHostViewComponentDescriptor>();
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (self = [super initWithFrame:frame]) {
    static const auto defaultProps = std::make_shared<const ClikgateOverlayHostViewProps>();
    _props = defaultProps;
    self.userInteractionEnabled = NO;
  }
  return self;
}

/// In the app's window: the add-on is told that messages may show over the app. It puts bottom
/// sheets, dialogs and full-screen messages in a window of its own above the app's, and takes them
/// away again; nothing of React Native's is touched.
- (void)didMoveToWindow
{
  [super didMoveToWindow];
  if (self.window != nil) {
    [[ClikgateMessagesRN shared] attachOverlays];
  }
}

@end

Class<RCTComponentViewProtocol> ClikgateOverlayHostViewCls(void)
{
  return RNClikgateOverlayHostView.class;
}
