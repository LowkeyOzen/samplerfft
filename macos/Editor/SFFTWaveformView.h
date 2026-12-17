#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface SFFTWaveformView : NSView

@property (nonatomic, assign) float regionStart;
@property (nonatomic, assign) float regionEnd;
@property (nonatomic, assign) float playheadNorm;
@property (nonatomic, assign) BOOL hasSource;

@property (nonatomic, copy, nullable) void (^onRegionChanged)(float startNorm, float endNorm);
@property (nonatomic, copy, nullable) void (^onSeekNorm)(float normPos);

- (void)setPeaksMin:(const float *)minVals max:(const float *)maxVals count:(int32_t)count;
- (void)clearPeaks;

@end

NS_ASSUME_NONNULL_END
