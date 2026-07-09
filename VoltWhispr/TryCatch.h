#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Bridges Objective-C `@try`/`@catch` into Swift.
///
/// Swift's `do`/`catch` only catches Swift `Error` — it cannot catch an
/// Objective-C `NSException`. Frameworks that throw `NSException` from their
/// Objective-C internals (e.g. `AVAudioNode.installTapOnBus`, which does this
/// for undocumented, device-specific preconditions) crash the process
/// unconditionally when called from Swift, no matter how many preconditions
/// the calling Swift code checks beforehand. This is the standard technique
/// to make such a call safely recoverable.
@interface TryCatch : NSObject

/// Runs `block`. Returns nil on success, or the caught exception's
/// "name: reason" description if `block` threw an `NSException`.
///
/// Explicit NS_SWIFT_NAME: the selector starts with "try", which Swift's
/// Objective-C importer auto-renames (to `try(_:)`) using its own heuristic —
/// naming it explicitly avoids depending on that implicit behavior.
+ (nullable NSString *)tryBlock:(void (^)(void))block NS_SWIFT_NAME(runCatchingException(_:));

@end

NS_ASSUME_NONNULL_END
