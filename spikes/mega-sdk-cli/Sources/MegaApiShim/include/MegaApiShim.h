#import <Foundation/Foundation.h>
#import "KumoGfx.h"

@class MEGASdk;

NS_ASSUME_NONNULL_BEGIN

@interface MegaApiShim : NSObject
/// Caps the SDK's in-memory node cache; the default is unlimited.
+ (void)setLRUCacheSize:(unsigned long long)size sdk:(MEGASdk *)sdk;
+ (unsigned long long)nodesInLRU:(MEGASdk *)sdk;
@end

NS_ASSUME_NONNULL_END
