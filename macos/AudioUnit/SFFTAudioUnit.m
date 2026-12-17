#import "SFFTAudioUnit.h"
#import "SFFTAudioFileLoader.h"
#import <AVFoundation/AVFoundation.h>
#import <stdatomic.h>
#import <math.h>
#import <errno.h>

typedef struct SFFTRenderContext {
    sfft_engine_t *engine;
    float *inScratch[2];
    float *outScratch[2];
    int32_t maxFrames;
    int32_t channelCount;
    _Atomic bool renderingOffline;
} SFFTRenderContext;

@interface SFFTAudioUnit () {
    sfft_engine_t *_engine;
    AUAudioUnitBus *_inputBus;
    AUAudioUnitBus *_outputBus;
    AUAudioUnitBusArray *_inputBusArray;
    AUAudioUnitBusArray *_outputBusArray;
    AUParameterTree *_parameterTree;
    SFFTRenderContext *_renderCtx;
    NSData *_sourceBookmark;
    NSString *_sourcePath;
}
@end

@implementation SFFTAudioUnit

@synthesize parameterTree = _parameterTree;

- (instancetype)initWithComponentDescription:(AudioComponentDescription)componentDescription
                                     options:(AudioComponentInstantiationOptions)options
                                       error:(NSError **)outError {
    self = [super initWithComponentDescription:componentDescription options:options error:outError];
    if (!self) {
        return nil;
    }

    _engine = sfft_create(1337);
    if (!_engine) {
        if (outError) {
            *outError = [NSError errorWithDomain:NSOSStatusErrorDomain code:kAudioUnitErr_FailedInitialization userInfo:nil];
        }
        return nil;
    }

    _renderCtx = (SFFTRenderContext *)calloc(1, sizeof(SFFTRenderContext));
    if (!_renderCtx) {
        if (outError) *outError = [NSError errorWithDomain:NSPOSIXErrorDomain code:ENOMEM userInfo:nil];
        return nil;
    }
    _renderCtx->engine = _engine;
    atomic_init(&_renderCtx->renderingOffline, false);

    AVAudioFormat *defaultFormat = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:44100.0 channels:2];
    _inputBus = [[AUAudioUnitBus alloc] initWithFormat:defaultFormat error:nil];
    _outputBus = [[AUAudioUnitBus alloc] initWithFormat:defaultFormat error:nil];
    _inputBus.maximumChannelCount = 2;
    _outputBus.maximumChannelCount = 2;

    _inputBusArray = [[AUAudioUnitBusArray alloc] initWithAudioUnit:self busType:AUAudioUnitBusTypeInput busses:@[_inputBus]];
    _outputBusArray = [[AUAudioUnitBusArray alloc] initWithAudioUnit:self busType:AUAudioUnitBusTypeOutput busses:@[_outputBus]];

    [self buildParameterTree];
    self.maximumFramesToRender = 4096;

    return self;
}

- (void)dealloc {
    [self freeScratchBuffers];
    if (_renderCtx) {
        free(_renderCtx);
        _renderCtx = NULL;
    }
    if (_engine) {
        sfft_destroy(_engine);
        _engine = NULL;
    }
}

- (sfft_engine_t *)engine {
    return _engine;
}

- (void)buildParameterTree {
    int32_t count = sfft_param_count();
    NSMutableArray<AUParameter *> *params = [NSMutableArray arrayWithCapacity:(NSUInteger)count];

    for (int32_t i = 0; i < count; i++) {
        sfft_param_info_t info;
        if (sfft_get_param_info(i, &info) != SFFT_OK) {
            continue;
        }
        NSString *ident = [NSString stringWithUTF8String:info.key];
        NSString *name = [NSString stringWithUTF8String:info.name];
        NSString *unitName = strlen(info.unit) > 0 ? [NSString stringWithUTF8String:info.unit] : nil;

        AudioUnitParameterUnit unit = kAudioUnitParameterUnit_Generic;
        AudioUnitParameterOptions flags = kAudioUnitParameterFlag_IsReadable | kAudioUnitParameterFlag_IsWritable;

        if (info.mapping == 2) {
            unit = kAudioUnitParameterUnit_Boolean;
        } else if (info.mapping == 3) {
            unit = kAudioUnitParameterUnit_Indexed;
        } else if (info.mapping == 1) {
            flags |= kAudioUnitParameterFlag_DisplayLogarithmic;
        }

        if (unitName) {
            if ([unitName isEqualToString:@"dB"]) unit = kAudioUnitParameterUnit_Decibels;
            else if ([unitName isEqualToString:@"Hz"]) unit = kAudioUnitParameterUnit_Hertz;
            else if ([unitName isEqualToString:@"ms"]) unit = kAudioUnitParameterUnit_Milliseconds;
            else if ([unitName isEqualToString:@"s"]) unit = kAudioUnitParameterUnit_Seconds;
        }

        AUParameter *p = [AUParameterTree createParameterWithIdentifier:ident
                                                                   name:name
                                                                address:(AUParameterAddress)info.id
                                                                    min:info.min_value
                                                                    max:info.max_value
                                                                   unit:unit
                                                               unitName:unitName
                                                                  flags:flags
                                                           valueStrings:nil
                                                    dependentParameters:nil];
        p.value = info.default_value;
        [params addObject:p];
    }

    _parameterTree = [AUParameterTree createTreeWithChildren:params];

    sfft_engine_t *eng = _engine;
    _parameterTree.implementorValueObserver = ^(AUParameter *param, AUValue value) {
        sfft_set_param(eng, (uint64_t)param.address, (float)value);
    };
    _parameterTree.implementorValueProvider = ^AUValue(AUParameter *param) {
        return (AUValue)sfft_get_param(eng, (uint64_t)param.address);
    };
}

- (AUAudioUnitBusArray *)inputBusses {
    return _inputBusArray;
}

- (AUAudioUnitBusArray *)outputBusses {
    return _outputBusArray;
}

- (BOOL)canProcessInPlace {
    return NO;
}

- (NSArray<NSNumber *> *)channelCapabilities {
    // AUAudioUnit's default (-1, -1) promises arbitrarily many matched channels.
    // The Odin engine and our buses support mono->mono and stereo->stereo only.
    return @[@1, @1, @2, @2];
}

- (BOOL)shouldChangeToFormat:(AVAudioFormat *)format forBus:(AUAudioUnitBus *)bus {
    return [super shouldChangeToFormat:format forBus:bus]
        && format.commonFormat == AVAudioPCMFormatFloat32
        && !format.interleaved
        && format.channelCount >= 1 && format.channelCount <= 2
        && isfinite(format.sampleRate) && format.sampleRate >= 8000.0 && format.sampleRate <= 384000.0;
}

- (NSTimeInterval)latency {
    double sr = _outputBus.format.sampleRate > 0 ? _outputBus.format.sampleRate : 44100.0;
    return (NSTimeInterval)sfft_fixed_latency_samples(_engine) / sr;
}

- (NSTimeInterval)tailTime {
    return sfft_tail_time_seconds(_engine);
}

- (void)setRenderingOffline:(BOOL)renderingOffline {
    [super setRenderingOffline:renderingOffline];
    if (_renderCtx) {
        atomic_store_explicit(&_renderCtx->renderingOffline, renderingOffline ? true : false, memory_order_release);
    }
}

- (void)freeScratchBuffers {
    if (!_renderCtx) return;
    for (int ch = 0; ch < 2; ch++) {
        free(_renderCtx->inScratch[ch]);
        free(_renderCtx->outScratch[ch]);
        _renderCtx->inScratch[ch] = NULL;
        _renderCtx->outScratch[ch] = NULL;
    }
    _renderCtx->maxFrames = 0;
    _renderCtx->channelCount = 0;
}

- (BOOL)allocateRenderResourcesAndReturnError:(NSError **)outError {
    if (![super allocateRenderResourcesAndReturnError:outError]) {
        return NO;
    }

    AVAudioFormat *outFmt = _outputBus.format;
    AVAudioFormat *inFmt = _inputBus.format;
    if (outFmt.commonFormat != AVAudioPCMFormatFloat32 || outFmt.interleaved
        || inFmt.commonFormat != AVAudioPCMFormatFloat32 || inFmt.interleaved
        || outFmt.channelCount < 1 || outFmt.channelCount > 2
        || inFmt.channelCount != outFmt.channelCount || inFmt.sampleRate != outFmt.sampleRate
        || !isfinite(outFmt.sampleRate) || outFmt.sampleRate < 8000 || outFmt.sampleRate > 384000) {
        [super deallocateRenderResources];
        if (outError) *outError = [NSError errorWithDomain:NSOSStatusErrorDomain code:kAudioUnitErr_FormatNotSupported userInfo:nil];
        return NO;
    }
    int32_t chCount = (int32_t)outFmt.channelCount;
    int32_t maxFrames = (int32_t)MAX(self.maximumFramesToRender, 512);

    [self freeScratchBuffers];
    for (int ch = 0; ch < 2; ch++) {
        _renderCtx->inScratch[ch] = (float *)calloc((size_t)maxFrames, sizeof(float));
        _renderCtx->outScratch[ch] = (float *)calloc((size_t)maxFrames, sizeof(float));
        if (!_renderCtx->inScratch[ch] || !_renderCtx->outScratch[ch]) {
            [self freeScratchBuffers];
            [super deallocateRenderResources];
            if (outError) *outError = [NSError errorWithDomain:NSPOSIXErrorDomain code:ENOMEM userInfo:nil];
            return NO;
        }
    }
    _renderCtx->maxFrames = maxFrames;
    _renderCtx->channelCount = chCount;

    sfft_status_t st = sfft_prepare(_engine, outFmt.sampleRate, chCount, maxFrames);
    if (st != SFFT_OK) {
        [self freeScratchBuffers];
        [super deallocateRenderResources];
        if (outError) {
            *outError = [NSError errorWithDomain:NSOSStatusErrorDomain code:kAudioUnitErr_FailedInitialization userInfo:nil];
        }
        return NO;
    }
    return YES;
}

- (void)deallocateRenderResources {
    sfft_unprepare(_engine);
    [self freeScratchBuffers];
    [super deallocateRenderResources];
}

- (void)reset {
    [super reset];
    sfft_reset(_engine);
}

- (AUInternalRenderBlock)internalRenderBlock {
    // Capture ONLY raw C pointer — zero Objective-C / ARC operations inside render block
    SFFTRenderContext *ctx = _renderCtx;

    return ^AUAudioUnitStatus(
        AudioUnitRenderActionFlags *actionFlags,
        const AudioTimeStamp *timestamp,
        AUAudioFrameCount frameCount,
        NSInteger outputBusNumber,
        AudioBufferList *outputData,
        const AURenderEvent *realtimeEventListHead,
        AURenderPullInputBlock pullInputBlock
    ) {
        if (!ctx || !ctx->engine || !outputData) {
            return kAudioUnitErr_Uninitialized;
        }
        if (frameCount == 0) {
            return noErr;
        }
        if ((int32_t)frameCount > ctx->maxFrames) {
            return kAudioUnitErr_TooManyFramesToProcess;
        }

        const int32_t chCount = ctx->channelCount;
        if (outputBusNumber != 0 || outputData->mNumberBuffers != (UInt32)chCount) {
            return kAudioUnitErr_FormatNotSupported;
        }
        for (int32_t ch = 0; ch < chCount; ch++) {
            const AudioBuffer *buffer = &outputData->mBuffers[ch];
            if (buffer->mNumberChannels != 1 || (buffer->mData && buffer->mDataByteSize < frameCount * sizeof(float))) {
                return kAudioUnitErr_FormatNotSupported;
            }
        }
        const float *inPtrs[2] = { ctx->inScratch[0], ctx->inScratch[1] };
        int32_t inChCount = 0;

        if (pullInputBlock != NULL) {
            AudioUnitRenderActionFlags pullFlags = 0;
            // Stack-safe for <= 2 channels via a 2-buffer layout
            struct {
                UInt32 mNumberBuffers;
                AudioBuffer mBuffers[2];
            } twoChABL;
            twoChABL.mNumberBuffers = (UInt32)chCount;
            for (int32_t ch = 0; ch < chCount; ch++) {
                twoChABL.mBuffers[ch].mNumberChannels = 1;
                twoChABL.mBuffers[ch].mDataByteSize = frameCount * sizeof(float);
                twoChABL.mBuffers[ch].mData = ctx->inScratch[ch];
            }
            AUAudioUnitStatus pullStatus = pullInputBlock(&pullFlags, timestamp, frameCount, 0, (AudioBufferList *)&twoChABL);
            if (pullStatus == noErr) {
                if (twoChABL.mNumberBuffers != (UInt32)chCount) return kAudioUnitErr_FormatNotSupported;
                for (int32_t ch = 0; ch < chCount; ch++) {
                    AudioBuffer *buffer = &twoChABL.mBuffers[ch];
                    if (pullFlags & kAudioUnitRenderAction_OutputIsSilence) {
                        memset(ctx->inScratch[ch], 0, (size_t)frameCount * sizeof(float));
                    } else {
                        if (!buffer->mData || buffer->mNumberChannels != 1 || buffer->mDataByteSize < frameCount * sizeof(float)) {
                            return kAudioUnitErr_FormatNotSupported;
                        }
                        // Hosts may return their own input buffer instead of filling scratch.
                        inPtrs[ch] = (const float *)buffer->mData;
                    }
                }
                inChCount = chCount;
            } else {
                if (pullStatus != kAudioUnitErr_NoConnection) return pullStatus;
                for (int32_t ch = 0; ch < chCount; ch++) {
                    memset(ctx->inScratch[ch], 0, (size_t)frameCount * sizeof(float));
                }
            }
        }

        sfft_param_event_t events[64];
        int32_t eventCount = 0;
        const AURenderEvent *ev = realtimeEventListHead;
        int32_t visited = 0;
        while (ev != NULL && eventCount < 64 && visited++ < 256) {
            if (ev->head.eventType == AURenderEventParameter || ev->head.eventType == AURenderEventParameterRamp) {
                int64_t offset = timestamp ? ev->parameter.eventSampleTime - (int64_t)timestamp->mSampleTime : 0;
                if (offset < 0) offset = 0;
                if (offset > (int64_t)frameCount) offset = (int64_t)frameCount;
                events[eventCount].sample_offset = (int32_t)offset;
                events[eventCount].param_id = (uint64_t)ev->parameter.parameterAddress;
                events[eventCount].value = (float)ev->parameter.value;
                eventCount++;
            }
            ev = ev->head.next;
        }

        float *outPtrs[2] = { ctx->outScratch[0], ctx->outScratch[1] };
        int32_t outBufCount = (int32_t)MIN(outputData->mNumberBuffers, (UInt32)chCount);
        for (int32_t ch = 0; ch < outBufCount; ch++) {
            if (outputData->mBuffers[ch].mData != NULL) {
                outPtrs[ch] = (float *)outputData->mBuffers[ch].mData;
            } else {
                outputData->mBuffers[ch].mData = outPtrs[ch];
            }
            outputData->mBuffers[ch].mDataByteSize = frameCount * sizeof(float);
        }

        bool offline = atomic_load_explicit(&ctx->renderingOffline, memory_order_acquire);
        sfft_render(ctx->engine, inPtrs, inChCount, outPtrs, chCount, (int32_t)frameCount, events, eventCount, offline);
        if (actionFlags) *actionFlags &= ~kAudioUnitRenderAction_OutputIsSilence;
        return noErr;
    };
}

- (NSDictionary<NSString *, id> *)fullState {
    NSMutableDictionary<NSString *, id> *state = [[super fullState] mutableCopy] ?: [NSMutableDictionary dictionary];
    @synchronized (self) {
        if (_sourceBookmark) state[@"samplerfft_source_bookmark"] = _sourceBookmark;
        if (_sourcePath) state[@"samplerfft_source_path"] = _sourcePath;
    }
    size_t outLen = 0;
    sfft_copy_state_json(_engine, NULL, 0, &outLen);
    if (outLen > 0 && outLen < 1024 * 1024) {
        char *buf = (char *)malloc(outLen + 1);
        if (buf) {
            if (sfft_copy_state_json(_engine, buf, outLen + 1, &outLen) == SFFT_OK) {
                buf[outLen] = '\0';
                NSString *jsonStr = [NSString stringWithUTF8String:buf];
                if (jsonStr) {
                    state[@"samplerfft_state_json"] = jsonStr;
                }
            }
            free(buf);
        }
    }
    return state;
}

- (void)setFullState:(NSDictionary<NSString *, id> *)fullState {
    [super setFullState:fullState];
    NSString *jsonStr = fullState[@"samplerfft_state_json"];
    if ([jsonStr isKindOfClass:[NSString class]]) {
        NSData *data = [jsonStr dataUsingEncoding:NSUTF8StringEncoding];
        if (data.length > 0 && data.length <= 1024 * 1024) {
            // Reopen through the native decoder so AIFF/M4A/MP3 state works too.
            id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if (![parsed isKindOfClass:[NSDictionary class]]) return;
            NSDictionary *decoded = parsed;
            NSString *path = decoded[@"source_path"];
            NSURL *sourceURL = nil;
            NSData *bookmark = fullState[@"samplerfft_source_bookmark"];
            if ([bookmark isKindOfClass:[NSData class]] && bookmark.length < 1024 * 1024) {
                BOOL stale = NO;
                sourceURL = [NSURL URLByResolvingBookmarkData:bookmark
                    options:NSURLBookmarkResolutionWithSecurityScope | NSURLBookmarkResolutionWithoutUI
                    relativeToURL:nil bookmarkDataIsStale:&stale error:nil];
            }
            if (!sourceURL && [path isKindOfClass:[NSString class]] && path.isAbsolutePath) {
                sourceURL = [NSURL fileURLWithPath:path];
            }
            if (sourceURL && [self loadAudioFileAtURL:sourceURL error:nil]) {
                NSMutableDictionary *updated = [decoded mutableCopy];
                updated[@"source_path"] = sourceURL.path;
                data = [NSJSONSerialization dataWithJSONObject:updated options:0 error:nil];
            }
            sfft_restore_state_json(_engine, (const char *)data.bytes, (size_t)data.length);
            // Sync AUParameterTree values
            for (AUParameter *p in _parameterTree.allParameters) {
                p.value = sfft_get_param(_engine, (uint64_t)p.address);
            }
        }
    }
}

- (BOOL)loadAudioFileAtURL:(NSURL *)url error:(NSError **)error {
    BOOL accessing = [url startAccessingSecurityScopedResource];
    BOOL loaded = [SFFTAudioFileLoader loadURL:url intoEngine:_engine error:error];
    if (loaded) {
        NSData *bookmark = [url bookmarkDataWithOptions:NSURLBookmarkCreationWithSecurityScope | NSURLBookmarkCreationSecurityScopeAllowOnlyReadAccess
            includingResourceValuesForKeys:nil relativeToURL:nil error:nil];
        @synchronized (self) {
            _sourceBookmark = bookmark;
            _sourcePath = url.path;
        }
    }
    if (accessing) [url stopAccessingSecurityScopedResource];
    return loaded;
}

- (BOOL)exportWAVToURL:(NSURL *)url durationSeconds:(double)duration error:(NSError **)error {
    if (!url || duration <= 0) return NO;
    double sr = _outputBus.format.sampleRate > 0 ? _outputBus.format.sampleRate : 44100.0;
    BOOL accessing = [url startAccessingSecurityScopedResource];
    sfft_status_t st = sfft_export_wav(_engine, url.path.UTF8String, duration, sr, true);
    if (accessing) [url stopAccessingSecurityScopedResource];
    if (st != SFFT_OK) {
        if (error) {
            *error = [NSError errorWithDomain:@"com.samplerfft.export" code:st userInfo:@{NSLocalizedDescriptionKey: @"Failed to export WAV"}];
        }
        return NO;
    }
    return YES;
}

- (BOOL)sendTransportCommand:(sfft_transport_cmd_t)cmd arg:(double)arg {
    return sfft_transport_command(_engine, cmd, arg) == SFFT_OK;
}

- (BOOL)copyTelemetry:(sfft_telemetry_t *)outTelemetry {
    return sfft_copy_telemetry(_engine, outTelemetry) == SFFT_OK;
}

- (BOOL)copyWaveformPeaksMin:(float *)outMin max:(float *)outMax buckets:(int32_t)buckets actual:(int32_t *)outActual {
    return sfft_copy_waveform_peaks(_engine, outMin, outMax, buckets, outActual) == SFFT_OK;
}

@end
