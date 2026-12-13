#import "RNClikgateMessages.h"

#if __has_include(<ClikgateReactNativeEngage/ClikgateReactNativeEngage-Swift.h>)
#import <ClikgateReactNativeEngage/ClikgateReactNativeEngage-Swift.h>
#else
#import "ClikgateReactNativeEngage-Swift.h"
#endif

static NSString *const kActionEvent = @"ClikgateMessagesAction";
static NSString *const kPathEvent = @"ClikgateMessagesPath";
static NSString *const kValuesEvent = @"ClikgateMessagesValues";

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
  // A question for the app's values that this run of the JavaScript was asked is answered with nothing, now
  [[ClikgateValuesRN shared] forget:leaving];
  onMain(^{
    [[ClikgateMessagesRN shared] forget:leaving];
  });
  [super invalidate];
}

- (NSArray<NSString *> *)supportedEvents
{
  return @[ kActionEvent, kPathEvent, kValuesEvent ];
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

/// Sends a page of the app, opened by a button, to JavaScript: it goes to the app's own deep link
/// listener there. NO when nobody listens. Never waits for an answer.
- (BOOL)emitPath:(NSString *)path data:(NSDictionary<NSString *, NSString *> *)data
{
  if (!_hasListeners) {
    return NO;
  }
  [self sendEventWithName:kPathEvent body:@{ @"path" : path, @"data" : data }];
  return YES;
}

/// Sends the add-on's question for the app's own values to JavaScript: its number and the names. NO
/// when nobody listens there. Any thread; the answer comes back through `answerValues`.
- (BOOL)emitValues:(NSInteger)ask needed:(NSArray<NSString *> *)needed
{
  if (!_hasListeners) {
    return NO;
  }
  [self sendEventWithName:kValuesEvent body:@{ @"ask" : @(ask), @"needed" : needed }];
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
            action:^BOOL(NSString *key, NSDictionary<NSString *, NSString *> *values) {
              return [weakSelf emitAction:key values:values];
            }
              path:^BOOL(NSString *path, NSDictionary<NSString *, NSString *> *data) {
                return [weakSelf emitPath:path data:data];
              }];
    }
    // Whether JavaScript has a function for the app's values: the add-on knows before it reads its
    // first message
    [module setValuesSource:[args[@"values"] isEqual:@YES]];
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

/// JavaScript's last overlay host is gone, or in-app messages went off: no message may show over
/// the app.
- (void)detachOverlays
{
  onMain(^{
    [[ClikgateMessagesRN shared] detachOverlays];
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

/// The app's own variables: names and, at the same positions, descriptions. Never a value.
- (void)setLocalVariables:(NSArray *)names descriptions:(NSArray *)descriptions
{
  onMain(^{
    [[ClikgateMessagesRN shared] setLocalVariables:names descriptions:descriptions];
  });
}

/// Whether this run of the JavaScript has a function that gives the app's values. The add-on asks
/// from a thread of its own and takes the answer on any thread: nothing of it needs the main thread.
- (void)setValuesSource:(BOOL)present
{
  __weak RNClikgateMessages *weakSelf = self;
  [[ClikgateValuesRN shared] listen:self
                               send:present ? ^BOOL(NSInteger ask, NSArray<NSString *> *needed) {
                                 return [weakSelf emitValues:ask needed:needed];
                               } : nil];
}

/// JavaScript's answer to a question for values, taken at once on the JavaScript thread. Late, twice
/// or unasked, it is dropped.
- (NSNumber *)answerValues:(double)ask values:(NSDictionary *)values
{
  if (!(ask >= 1 && ask <= INT32_MAX) || ![values isKindOfClass:NSDictionary.class]) {
    return @NO;
  }
  return @([[ClikgateValuesRN shared] answer:(NSInteger)ask values:values]);
}

- (void)pair:(NSString *)text resolve:(RCTPromiseResolveBlock)resolve reject:(RCTPromiseRejectBlock)reject
{
  onMain(^{
    // Answered once, whatever the add-on does with its callback
    __block BOOL answered = NO;
    [[ClikgateMessagesRN shared] pair:text
                             completion:^(BOOL paired) {
                               if (answered) {
                                 return;
                               }
                               answered = YES;
                               resolve(@(paired));
                             }];
  });
}

- (void)unpair
{
  onMain(^{
    [[ClikgateMessagesRN shared] unpair];
  });
}

- (void)checkSetup:(RCTPromiseResolveBlock)resolve reject:(RCTPromiseRejectBlock)reject
{
  onMain(^{
    __block BOOL answered = NO;
    [[ClikgateMessagesRN shared] checkSetup:^(NSDictionary *answer) {
      if (answered) {
        return;
      }
      answered = YES;
      resolve(answer);
    }];
  });
}

/// A tool for Test mode: JavaScript calls it only while the app's Clikgate SDK key is a test key.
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
