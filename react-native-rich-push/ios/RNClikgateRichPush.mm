#import "RNClikgateRichPush.h"

#if __has_include(<ClikgateReactNativeRichPush/ClikgateReactNativeRichPush-Swift.h>)
#import <ClikgateReactNativeRichPush/ClikgateReactNativeRichPush-Swift.h>
#else
#import "ClikgateReactNativeRichPush-Swift.h"
#endif

@implementation RNClikgateRichPush

RCT_EXPORT_MODULE(ClikgateRichPush)

+ (BOOL)requiresMainQueueSetup
{
  return NO;
}

- (NSNumber *)install:(NSArray *)signingKeys appGroup:(NSString *_Nullable)appGroup
{
  @try {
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
