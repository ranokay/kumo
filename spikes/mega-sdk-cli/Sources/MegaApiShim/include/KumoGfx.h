#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Drives the graphics-processor experiments (`MegaSpike gfx ...`). It builds the MegaApi itself,
/// because the Objective-C wrapper has no initializer that takes a graphics provider.
@interface KumoGfxBench : NSObject
/// Runs one `gfx` subcommand and returns the process exit status.
+ (int)runWithArguments:(NSArray<NSString *> *)arguments;
@end

NS_ASSUME_NONNULL_END
