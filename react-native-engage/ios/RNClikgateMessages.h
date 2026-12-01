#import <React/RCTEventEmitter.h>
#import <RNClikgateMessagesSpec/RNClikgateMessagesSpec.h>

NS_ASSUME_NONNULL_BEGIN

/// The `ClikgateMessages` TurboModule. The implementation lives in Swift (ClikgateMessagesRN); this
/// class adapts it to the codegen spec and emits `ClikgateMessagesAction`.
@interface RNClikgateMessages : RCTEventEmitter <NativeClikgateMessagesSpec>
@end

NS_ASSUME_NONNULL_END
