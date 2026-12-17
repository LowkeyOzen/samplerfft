#import <Foundation/Foundation.h>
#import "samplerfft.h"

NS_ASSUME_NONNULL_BEGIN

@interface SFFTAudioFileLoader : NSObject

+ (BOOL)loadURL:(NSURL *)url intoEngine:(sfft_engine_t *)engine error:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END
