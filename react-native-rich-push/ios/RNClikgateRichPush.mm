#import "RNClikgateRichPush.h"

#import <React/RCTBridgeModule.h> // RCTCallableJSModules (its own header isn't in prebuilt React Native)
#import <UIKit/UIKit.h>
#import <UserNotifications/UserNotifications.h> // before the Swift header, which names UserNotifications classes

#if __has_include(<ClikgateReactNativeRichPush/ClikgateReactNativeRichPush-Swift.h>)
#import <ClikgateReactNativeRichPush/ClikgateReactNativeRichPush-Swift.h>
#else
#import "ClikgateReactNativeRichPush-Swift.h"
#endif

// The module that is live now (the last one JavaScript installed with), and a page of the app that was tapped
// before it was, handed over when it is
static __weak RNClikgateRichPush *live;
static NSDictionary *held;
static NSDate *heldAt;

@interface RNClikgateRichPush ()
- (BOOL)emitLink:(NSDictionary *)link;
@end

/// A page of the app goes to the Clikgate SDK's JavaScript, to the app's `Clikgate.onDeepLink` listeners, as a
/// button of an in-app message sends it. Set once the app has started, before the tap that started it arrives.
/// (A constructor, not `+load`: RCT_EXPORT_MODULE defines the module's `+load`.)
__attribute__((constructor)) static void RNClikgateRichPushListen(void)
{
  __block id started = [[NSNotificationCenter defaultCenter]
      addObserverForName:UIApplicationDidFinishLaunchingNotification
                  object:nil
                   queue:[NSOperationQueue mainQueue]
              usingBlock:^(NSNotification *note) {
                [[NSNotificationCenter defaultCenter] removeObserver:started];
                [ClikgateRichPushRN listen:^BOOL(NSString *path, NSString *url, NSDictionary<NSString *, NSString *> *data) {
                  NSDictionary *link = @{
                    @"url" : url ?: (id)[NSNull null], @"path" : path ?: (id)[NSNull null], @"data" : data,
                    @"isDeferred" : @NO,
                    @"clickId" : [NSNull null], @"matchType" : @"in_app_message", @"link" : [NSNull null],
                    @"referral" : [NSNull null], @"blockMessage" : [NSNull null]
                  };
                  if (![live emitLink:link]) {
                    held = link;
                    heldAt = [NSDate date];
                  }
                  return YES;
                }];
              }];
}

@implementation RNClikgateRichPush

@synthesize callableJSModules = _callableJSModules;

RCT_EXPORT_MODULE(ClikgateRichPush)

- (BOOL)emitLink:(NSDictionary *)link
{
  RCTCallableJSModules *js = self.callableJSModules;
  if (js == nil) {
    return NO;
  }
  [js invokeModule:@"RCTDeviceEventEmitter" method:@"emit" withArgs:@[ @"ClikgateDeepLink", link ]];
  return YES;
}

+ (BOOL)requiresMainQueueSetup
{
  return NO;
}

- (NSNumber *)install:(NSArray *)signingKeys appGroup:(NSString *_Nullable)appGroup
{
  @try {
    dispatch_async(dispatch_get_main_queue(), ^{
      live = self;
      NSDictionary *waiting = held;
      held = nil;
      if (waiting != nil && heldAt.timeIntervalSinceNow > -60) {
        [self emitLink:waiting];
      }
    });
    return @([ClikgateRichPushRN installWithSigningKeys:signingKeys appGroup:appGroup]);
  } @catch (NSException *exception) {
    return @NO;
  }
}

- (NSNumber *)handle:(NSDictionary *)data
{
  @try {
    return @([ClikgateRichPushRN handle:data]);
  } @catch (NSException *exception) {
    return @NO;
  }
}

- (std::shared_ptr<facebook::react::TurboModule>)getTurboModule:
    (const facebook::react::ObjCTurboModule::InitParams &)params
{
  return std::make_shared<facebook::react::NativeClikgateRichPushSpecJSI>(params);
}

@end
