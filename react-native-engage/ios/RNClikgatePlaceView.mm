#import "RNClikgatePlaceView.h"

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

static NSString *_Nullable textOf(const std::string &value)
{
  return value.empty() ? nil : [NSString stringWithUTF8String:value.c_str()];
}

@implementation RNClikgatePlaceView {
  ClikgateRNPlaceContainer *_container;
}

+ (ComponentDescriptorProvider)componentDescriptorProvider
{
  return concreteComponentDescriptorProvider<ClikgatePlaceViewComponentDescriptor>();
}

/// A place is never handed on to another component: each one has a native view of its own, made
/// when it appears and gone when it goes.
+ (BOOL)shouldBeRecycled
{
  return NO;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (self = [super initWithFrame:frame]) {
    static const auto defaultProps = std::make_shared<const ClikgatePlaceViewProps>();
    _props = defaultProps;

    _container = [[ClikgateRNPlaceContainer alloc] initWithFrame:self.bounds];
    __weak RNClikgatePlaceView *weakSelf = self;
    _container.onHeight = ^BOOL(CGFloat height, BOOL moving) {
      return [weakSelf tellHeight:height moving:moving];
    };
    self.contentView = _container;
  }
  return self;
}

/// Tells JavaScript the height the place needs. NO when JavaScript can't be told yet (the view asks
/// again at its next layout). Nothing waits for an answer.
- (BOOL)tellHeight:(CGFloat)height moving:(BOOL)moving
{
  if (!_eventEmitter) {
    return NO;
  }
  ClikgatePlaceViewEventEmitter::OnPlaceHeight event{};
  event.height = static_cast<double>(height);
  event.animated = moving == YES;
  static_cast<const ClikgatePlaceViewEventEmitter &>(*_eventEmitter).onPlaceHeight(event);
  return YES;
}

- (void)updateProps:(const Props::Shared &)props oldProps:(const Props::Shared &)oldProps
{
  const auto &next = *std::static_pointer_cast<const ClikgatePlaceViewProps>(props);
  [_container setPlace:textOf(next.placeKey) screen:textOf(next.screenName)];
  [super updateProps:props oldProps:oldProps];
}

/// Older React Native versions keep component views to use them again: nothing of the place stays.
- (void)prepareForRecycle
{
  [super prepareForRecycle];
  [_container clear];
}

- (void)invalidate
{
  [_container clear];
}

@end

Class<RCTComponentViewProtocol> ClikgatePlaceViewCls(void)
{
  return RNClikgatePlaceView.class;
}
