#import "RNClikgateEngageGuidance.h"

#import <UIKit/UIKit.h>

// The guidance add-on is compiled into this pod's module (ios/BundledSDK); its Objective-C entry points are in the
// module's generated header.
#if __has_include(<ClikgateReactNativeEngageGuidance/ClikgateReactNativeEngageGuidance-Swift.h>)
#import <ClikgateReactNativeEngageGuidance/ClikgateReactNativeEngageGuidance-Swift.h>
#else
#import "ClikgateReactNativeEngageGuidance-Swift.h"
#endif

// React Native's own view property that holds a view's nativeID; `<ClikgateAnchor name>` sets it to this prefix and
// the name. Only this property of each view is read.
@protocol RNClikgateNativeId
@property (nonatomic, readonly, nullable) NSString *nativeId;
@end

static NSString *const kAnchorPrefix = @"clikgate-anchor:";

/// Adds the marked views in `view` to `found`, by anchor name (the first view of a name wins).
static void RNClikgateCollectAnchors(UIView *view, NSMutableDictionary *found)
{
  // (Only a property that answers an object: another library's `nativeId` of another kind is never called)
  if ([view respondsToSelector:@selector(nativeId)] &&
      [view methodSignatureForSelector:@selector(nativeId)].methodReturnType[0] == '@') {
    NSString *nativeId = ((id<RNClikgateNativeId>)view).nativeId;
    if ([nativeId isKindOfClass:[NSString class]] && [nativeId hasPrefix:kAnchorPrefix]) {
      NSString *name = [nativeId substringFromIndex:kAnchorPrefix.length];
      if (found[name] == nil) {
        found[name] = view;
      }
    }
  }
  for (UIView *child in view.subviews) {
    RNClikgateCollectAnchors(child, found);
  }
}

@implementation RNClikgateEngageGuidance

RCT_EXPORT_MODULE(ClikgateEngageGuidance)

+ (BOOL)requiresMainQueueSetup
{
  return NO;
}

// The guidance add-on's entry points are Objective-C (`ClikgateGuidance`, safe from any thread), so no Swift glue.
- (NSNumber *)install
{
  @try {
    // Once per app run, however often JavaScript reloads
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      [ClikgateGuidance addAnchorFinder:^NSDictionary *(UIWindow *window) {
        NSMutableDictionary *found = [NSMutableDictionary new];
        RNClikgateCollectAnchors(window, found);
        return found;
      }];
    });
    [ClikgateGuidance install];
    return @YES;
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
