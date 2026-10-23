#import "MegaApiShim.h"
#import "MEGASdk.h"
#include "megaapi.h"

// Declared in the SDK's private MEGASdk+init.h, which its package does not export.
@interface MEGASdk (CPtr)
- (nullable mega::MegaApi *)getCPtr;
@end

@implementation MegaApiShim

+ (void)setLRUCacheSize:(unsigned long long)size sdk:(MEGASdk *)sdk {
    [sdk getCPtr]->setLRUCacheSize(size);
}

+ (unsigned long long)nodesInLRU:(MEGASdk *)sdk {
    return [sdk getCPtr]->getNumNodesAtCacheLRU();
}

+ (BOOL)setMaxDownloadSpeed:(long long)bytesPerSecond sdk:(MEGASdk *)sdk {
    return [sdk getCPtr]->setMaxDownloadSpeed(bytesPerSecond);
}

+ (void)setStreamingMinimumRate:(int)bytesPerSecond sdk:(MEGASdk *)sdk {
    [sdk getCPtr]->setStreamingMinimumRate(bytesPerSecond);
}

@end
