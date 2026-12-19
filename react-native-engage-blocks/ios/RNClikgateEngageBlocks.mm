#import "RNClikgateEngageBlocks.h"

#if __has_include(<ClikgateReactNativeEngageBlocks/ClikgateReactNativeEngageBlocks-Swift.h>)
#import <ClikgateReactNativeEngageBlocks/ClikgateReactNativeEngageBlocks-Swift.h>
#else
#import "ClikgateReactNativeEngageBlocks-Swift.h"
#endif

@implementation RNClikgateEngageBlocks

RCT_EXPORT_MODULE(ClikgateEngageBlocks)

+ (BOOL)requiresMainQueueSetup
{
  return NO;
}

- (NSNumber *)install
{
  @try {
    return @([ClikgateEngageBlocksRN install]);
  } @catch (NSException *exception) {
    return @NO;
  }
}

- (std::shared_ptr<facebook::react::TurboModule>)getTurboModule:
    (const facebook::react::ObjCTurboModule::InitParams &)params
{
  return std::make_shared<facebook::react::NativeClikgateEngageBlocksSpecJSI>(params);
}

@end
