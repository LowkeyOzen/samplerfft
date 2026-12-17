#import <AVFoundation/AVFoundation.h>
#import "SFFTAudioUnit.h"
#include <assert.h>
#include <stdio.h>

int main(void) {
    @autoreleasepool {
        AudioComponentDescription description = {
            .componentType = kAudioUnitType_Effect,
            .componentSubType = 'sfft',
            .componentManufacturer = 'SFFT',
        };
        [AUAudioUnit registerSubclass:SFFTAudioUnit.class asComponentDescription:description
                                name:@"SamplerFFT: Channel Test" version:65536];
        NSError *error = nil;
        SFFTAudioUnit *unit = [[SFFTAudioUnit alloc] initWithComponentDescription:description options:0 error:&error];
        assert(unit && !error);
        assert(([unit.channelCapabilities isEqualToArray:@[@1, @1, @2, @2]]));

        for (AVAudioChannelCount channels = 1; channels <= 2; channels++) {
            AVAudioFormat *format = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:channels];
            assert([unit.inputBusses[0] setFormat:format error:&error]);
            assert([unit.outputBusses[0] setFormat:format error:&error]);
            assert([unit allocateRenderResourcesAndReturnError:&error]);

            float input[2][64], output[2][64];
            struct { UInt32 mNumberBuffers; AudioBuffer mBuffers[2]; } buffers = {0};
            buffers.mNumberBuffers = channels;
            for (unsigned ch = 0; ch < channels; ch++) {
                for (unsigned i = 0; i < 64; i++) input[ch][i] = 0.25f;
                buffers.mBuffers[ch] = (AudioBuffer){1, sizeof(output[ch]), output[ch]};
            }
            // Input providers may replace mData instead of filling the supplied scratch.
            float *inputLeft = input[0], *inputRight = input[1];
            AURenderPullInputBlock pull = ^AUAudioUnitStatus(AudioUnitRenderActionFlags *flags,
                const AudioTimeStamp *time, AUAudioFrameCount frames, NSInteger bus, AudioBufferList *data) {
                (void)flags; (void)time; (void)frames; (void)bus;
                for (UInt32 ch = 0; ch < data->mNumberBuffers; ch++) data->mBuffers[ch].mData = ch == 0 ? inputLeft : inputRight;
                return noErr;
            };
            AudioTimeStamp timestamp = {.mSampleTime = 0, .mFlags = kAudioTimeStampSampleTimeValid};
            AudioUnitRenderActionFlags flags = 0;
            assert(unit.internalRenderBlock(&flags, &timestamp, 64, 0, (AudioBufferList *)&buffers, NULL, pull) == noErr);
            for (unsigned ch = 0; ch < channels; ch++) {
                assert(output[ch][0] == 0);
                for (unsigned i = 1; i < 64; i++) assert(output[ch][i] == 0.25f);
            }
            [unit deallocateRenderResources];
        }

        AVAudioFormat *unsupported = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:4];
        assert(![unit.inputBusses[0] setFormat:unsupported error:&error]);
        puts("Native AU mono/stereo negotiation and input-buffer test PASSED");
    }
    return 0;
}
