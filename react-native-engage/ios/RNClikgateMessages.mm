#import "RNClikgateMessages.h"

#if __has_include(<ClikgateReactNativeEngage/ClikgateReactNativeEngage-Swift.h>)
#import <ClikgateReactNativeEngage/ClikgateReactNativeEngage-Swift.h>
#else
#import "ClikgateReactNativeEngage-Swift.h"
#endif

static NSString *const kActionEvent = @"ClikgateMessagesAction";

/// How this native code and the package's JavaScript talk to each other (src/version.ts names the same number).
static const NSInteger kBridge = 1;

/// The version of @clikgate/react-native-engage this native code was built from (package.json).
static NSString *const kVersion = @"3.0.0";

/// Runs a block on the main thread, where the Clikgate Engage add-on is used. Nothing waits for it.
static void onMain(dispatch_block_t block)
{
  dispatch_async(dispatch_get_main_queue(), block);
}

@implementation RNClikgateMessages {
  BOOL _hasListeners;
}

RCT_EXPORT_MODULE(ClikgateMessages)

+ (BOOL)requiresMainQueueSetup
{
  return NO;
}

- (void)invalidate
{
  // Held until the main thread has heard of it, so that it is told apart from the module of the next run
  RNClikgateMessages *leaving = self;
  onMain(^{
    [[ClikgateMessagesRN shared] forget:leaving];
  });
  [super invalidate];
}

- (NSArray<NSString *> *)supportedEvents
{
  return @[ kActionEvent ];
}

- (void)startObserving
{
  _hasListeners = YES;
}

- (void)stopObserving
{
  _hasListeners = NO;
}

// `addListener:` / `removeListeners:` come from RCTEventEmitter (listener counting drives
// startObserving / stopObserving).

/// Sends a custom action's tap to JavaScript. NO when nobody listens there. Never waits for an answer.
- (BOOL)emitAction:(NSString *)key values:(NSDictionary<NSString *, NSString *> *)values
{
  if (!_hasListeners) {
    return NO;
  }
  [self sendEventWithName:kActionEvent body:@{ @"key" : key, @"values" : values }];
  return YES;
}

/// What this build's native side is. Answered at once, on the JavaScript thread: nothing is touched.
- (NSDictionary *)info
{
  return @{ @"bridge" : @(kBridge), @"version" : kVersion, @"platform" : @"ios" };
}

- (void)configure:(NSDictionary *)args resolve:(RCTPromiseResolveBlock)resolve reject:(RCTPromiseRejectBlock)reject
{
  __weak RNClikgateMessages *weakSelf = self;
  onMain(^{
    RNClikgateMessages *module = weakSelf;
    ClikgateMessagesRN *impl = [ClikgateMessagesRN shared];
    if (module != nil) {
      [impl listen:module
              emit:^BOOL(NSString *key, NSDictionary<NSString *, NSString *> *values) {
                return [weakSelf emitAction:key values:values];
              }];
    }
    resolve([impl configure:args]);
  });
}

- (void)setTheme:(NSDictionary *)theme
{
  onMain(^{
    [[ClikgateMessagesRN shared] setTheme:theme];
  });
}

- (void)setLanguage:(NSString *)code
{
  onMain(^{
    [[ClikgateMessagesRN shared] setLanguage:code];
  });
}

- (void)setScreen:(NSString *)name
{
  onMain(^{
    [[ClikgateMessagesRN shared] setScreen:name];
  });
}

- (void)setEnabled:(BOOL)enabled
{
  onMain(^{
    [[ClikgateMessagesRN shared] setEnabled:enabled];
  });
}

/// JavaScript's overlay host is in the app's tree: messages may show over the app. The add-on puts
/// bottom sheets, dialogs and full-screen messages in a window of its own above the app's, and
/// takes them away again; nothing of React Native's is touched.
- (void)attachOverlays
{
  onMain(^{
    [[ClikgateMessagesRN shared] attachOverlays];
  });
}

- (void)registerActions:(NSArray *)keys
{
  onMain(^{
    [[ClikgateMessagesRN shared] registerActions:keys];
  });
}

- (void)registerPaths:(NSArray *)paths
{
  onMain(^{
    [[ClikgateMessagesRN shared] registerPaths:paths];
  });
}

- (void)actionFailed:(NSString *)key
{
  onMain(^{
    [[ClikgateMessagesRN shared] actionFailed:key];
  });
}

- (void)placeFailed:(NSString *)placeKey reason:(NSString *)reason
{
  onMain(^{
    [[ClikgateMessagesRN shared] placeFailed:placeKey reason:reason];
  });
}

- (void)pair:(NSString *)text resolve:(RCTPromiseResolveBlock)resolve reject:(RCTPromiseRejectBlock)reject
{
  onMain(^{
    [[ClikgateMessagesRN shared] pair:text
                             completion:^(BOOL paired) {
                               resolve(@(paired));
                             }];
  });
}

- (void)checkSetup:(RCTPromiseResolveBlock)resolve reject:(RCTPromiseRejectBlock)reject
{
  onMain(^{
    [[ClikgateMessagesRN shared] checkSetup:^(NSDictionary *answer) {
      resolve(answer);
    }];
  });
}

- (void)clearCache
{
  onMain(^{
    [[ClikgateMessagesRN shared] clearCache];
  });
}

- (void)setDebugLog:(BOOL)enabled
{
  onMain(^{
    [[ClikgateMessagesRN shared] setDebugLog:enabled];
  });
}

- (std::shared_ptr<facebook::react::TurboModule>)getTurboModule:
    (const facebook::react::ObjCTurboModule::InitParams &)params
{
  return std::make_shared<facebook::react::NativeClikgateMessagesSpecJSI>(params);
}

@end
