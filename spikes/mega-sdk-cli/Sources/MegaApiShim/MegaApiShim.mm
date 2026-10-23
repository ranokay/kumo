#import "MegaApiShim.h"
#import "MEGASdk.h"
#import "MEGANode.h"
#include "megaapi.h"

// Declared in the SDK's private MEGASdk+init.h, which its package does not export.
@interface MEGASdk (CPtr)
- (nullable mega::MegaApi *)getCPtr;
@end

// Declared in the SDK's private MEGANode+init.h.
@interface MEGANode (CPtr)
- (mega::MegaNode *)getCPtr;
@end

@implementation MegaApiShim

+ (void)setLRUCacheSize:(unsigned long long)size sdk:(MEGASdk *)sdk {
    [sdk getCPtr]->setLRUCacheSize(size);
}

+ (unsigned long long)nodesInLRU:(MEGASdk *)sdk {
    return [sdk getCPtr]->getNumNodesAtCacheLRU();
}

+ (NSString *)fileAttributes:(MEGANode *)node {
    char *fa = [node getCPtr]->getFileAttrString();
    if (!fa) return nil;
    NSString *result = [NSString stringWithUTF8String:fa];
    delete[] fa;
    return result;
}

@end
