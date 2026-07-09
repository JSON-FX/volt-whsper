#import "TryCatch.h"

@implementation TryCatch

+ (nullable NSString *)tryBlock:(void (^)(void))block {
    @try {
        block();
        return nil;
    } @catch (NSException *exception) {
        NSString *name = exception.name ?: @"NSException";
        NSString *reason = exception.reason ?: @"(no reason)";
        return [NSString stringWithFormat:@"%@: %@", name, reason];
    }
}

@end
