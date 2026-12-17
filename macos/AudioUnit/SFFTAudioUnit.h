#import <AudioToolbox/AudioToolbox.h>
#import "samplerfft.h"

NS_ASSUME_NONNULL_BEGIN

@interface SFFTAudioUnit : AUAudioUnit

@property (nonatomic, readonly, nullable) sfft_engine_t *engine;

- (BOOL)loadAudioFileAtURL:(NSURL *)url error:(NSError * _Nullable * _Nullable)error;
- (BOOL)exportWAVToURL:(NSURL *)url durationSeconds:(double)duration error:(NSError * _Nullable * _Nullable)error;
- (BOOL)sendTransportCommand:(sfft_transport_cmd_t)cmd arg:(double)arg;
- (BOOL)copyTelemetry:(sfft_telemetry_t *)outTelemetry;
- (BOOL)copyWaveformPeaksMin:(float *)outMin max:(float *)outMax buckets:(int32_t)buckets actual:(int32_t *)outActual;

@end

NS_ASSUME_NONNULL_END
