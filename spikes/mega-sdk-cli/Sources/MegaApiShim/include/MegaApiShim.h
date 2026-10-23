#import <Foundation/Foundation.h>

@class MEGASdk;
@class MEGANode;

NS_ASSUME_NONNULL_BEGIN

@interface MegaApiShim : NSObject
/// Caps the SDK's in-memory node cache; the default is unlimited.
+ (void)setLRUCacheSize:(unsigned long long)size sdk:(MEGASdk *)sdk;
+ (unsigned long long)nodesInLRU:(MEGASdk *)sdk;
/// The node's raw file-attribute string, such as `1234:0*<handle>/1234:1*<handle>`.
+ (nullable NSString *)fileAttributes:(MEGANode *)node;
@end

NS_ASSUME_NONNULL_END
