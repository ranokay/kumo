#import <Foundation/Foundation.h>

@class MEGASdk;

NS_ASSUME_NONNULL_BEGIN

@interface MegaApiShim : NSObject
/// Caps the SDK's in-memory node cache; the default is unlimited.
+ (void)setLRUCacheSize:(unsigned long long)size sdk:(MEGASdk *)sdk;
+ (unsigned long long)nodesInLRU:(MEGASdk *)sdk;
/// Caps the client's download speed in bytes per second; 0 or less is unlimited.
+ (BOOL)setMaxDownloadSpeed:(long long)bytesPerSecond sdk:(MEGASdk *)sdk;
/// The rate below which a stream fails with EAGAIN: -1 for the SDK's default, 0 for none.
+ (void)setStreamingMinimumRate:(int)bytesPerSecond sdk:(MEGASdk *)sdk;
@end

NS_ASSUME_NONNULL_END
