#import "RNClikgateEngageGuidance.h"

#if __has_include(<ClikgateReactNativeEngageGuidance/ClikgateReactNativeEngageGuidance-Swift.h>)
#import <ClikgateReactNativeEngageGuidance/ClikgateReactNativeEngageGuidance-Swift.h>
#else
#import "ClikgateReactNativeEngageGuidance-Swift.h"
#endif

@implementation RNClikgateEngageGuidance

RCT_EXPORT_MODULE(ClikgateEngageGuidance)

+ (BOOL)requiresMainQueueSetup
{
  return NO;
}

- (NSNumber *)install
{
  @try {
    return @([ClikgateEngageGuidanceRN install]);
  } @catch (NSException *exception) {
    return @NO;
  }
}

- (std::shared_ptr<facebook::react::TurboModule>)getTurboModule:
    (const facebook::react::ObjCTurboModule::InitParams &)params
{
  return std::make_shared<facebook::react::NativeClikgateEngageGuidanceSpecJSI>(params);
}

@end
