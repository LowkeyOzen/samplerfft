#import "SFFTAudioFileLoader.h"
#import <AudioToolbox/AudioToolbox.h>
#import <errno.h>

@implementation SFFTAudioFileLoader

+ (BOOL)loadURL:(NSURL *)url intoEngine:(sfft_engine_t *)engine error:(NSError * _Nullable * _Nullable)error {
    if (!url || !engine) {
        if (error) {
            *error = [NSError errorWithDomain:@"com.samplerfft.loader" code:1 userInfo:@{NSLocalizedDescriptionKey: @"Invalid URL or engine"}];
        }
        return NO;
    }

    BOOL accessing = [url startAccessingSecurityScopedResource];
    ExtAudioFileRef extFile = NULL;
    OSStatus status = ExtAudioFileOpenURL((__bridge CFURLRef)url, &extFile);
    if (status != noErr || extFile == NULL) {
        if (accessing) [url stopAccessingSecurityScopedResource];
        if (error) {
            *error = [NSError errorWithDomain:NSOSStatusErrorDomain code:status userInfo:@{NSLocalizedDescriptionKey: @"Failed to open audio file"}];
        }
        return NO;
    }

    AudioStreamBasicDescription fileFormat = {0};
    UInt32 propSize = sizeof(fileFormat);
    status = ExtAudioFileGetProperty(extFile, kExtAudioFileProperty_FileDataFormat, &propSize, &fileFormat);
    if (status != noErr || fileFormat.mSampleRate <= 0 || fileFormat.mChannelsPerFrame == 0) {
        ExtAudioFileDispose(extFile);
        if (accessing) [url stopAccessingSecurityScopedResource];
        if (error) {
            *error = [NSError errorWithDomain:NSOSStatusErrorDomain code:status userInfo:@{NSLocalizedDescriptionKey: @"Unsupported audio file format"}];
        }
        return NO;
    }

    if (fileFormat.mChannelsPerFrame > 2) {
        ExtAudioFileDispose(extFile);
        if (accessing) [url stopAccessingSecurityScopedResource];
        if (error) *error = [NSError errorWithDomain:@"com.samplerfft.loader" code:3 userInfo:@{NSLocalizedDescriptionKey: @"Only mono and stereo files are supported"}];
        return NO;
    }
    UInt32 channels = fileFormat.mChannelsPerFrame;
    AudioStreamBasicDescription clientFormat = {0};
    clientFormat.mSampleRate = fileFormat.mSampleRate;
    clientFormat.mFormatID = kAudioFormatLinearPCM;
    clientFormat.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved;
    clientFormat.mBytesPerPacket = sizeof(float);
    clientFormat.mFramesPerPacket = 1;
    clientFormat.mBytesPerFrame = sizeof(float);
    clientFormat.mChannelsPerFrame = channels;
    clientFormat.mBitsPerChannel = 32;

    status = ExtAudioFileSetProperty(extFile, kExtAudioFileProperty_ClientDataFormat, sizeof(clientFormat), &clientFormat);
    if (status != noErr) {
        ExtAudioFileDispose(extFile);
        if (accessing) [url stopAccessingSecurityScopedResource];
        if (error) {
            *error = [NSError errorWithDomain:NSOSStatusErrorDomain code:status userInfo:@{NSLocalizedDescriptionKey: @"Failed to configure PCM client format"}];
        }
        return NO;
    }

    SInt64 totalFrames = 0;
    propSize = sizeof(totalFrames);
    status = ExtAudioFileGetProperty(extFile, kExtAudioFileProperty_FileLengthFrames, &propSize, &totalFrames);
    if (status != noErr || totalFrames <= 0) {
        ExtAudioFileDispose(extFile);
        if (accessing) [url stopAccessingSecurityScopedResource];
        if (error) {
            *error = [NSError errorWithDomain:NSOSStatusErrorDomain code:status userInfo:@{NSLocalizedDescriptionKey: @"Audio file is empty"}];
        }
        return NO;
    }

    // Cap decoded planar buffers to 256 MiB
    const SInt64 maxFrames = (256 * 1024 * 1024) / (SInt64)(channels * sizeof(float));
    if (totalFrames > maxFrames) {
        ExtAudioFileDispose(extFile);
        if (accessing) [url stopAccessingSecurityScopedResource];
        if (error) *error = [NSError errorWithDomain:@"com.samplerfft.loader" code:4 userInfo:@{NSLocalizedDescriptionKey: @"Decoded audio exceeds the 256 MiB limit"}];
        return NO;
    }

    float *ch0 = (float *)calloc((size_t)totalFrames, sizeof(float));
    float *ch1 = channels > 1 ? (float *)calloc((size_t)totalFrames, sizeof(float)) : NULL;
    if (!ch0 || (channels > 1 && !ch1)) {
        free(ch0);
        free(ch1);
        ExtAudioFileDispose(extFile);
        if (accessing) [url stopAccessingSecurityScopedResource];
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:ENOMEM userInfo:@{NSLocalizedDescriptionKey: @"Out of memory decoding audio"}];
        }
        return NO;
    }

    const UInt32 chunkSize = 8192;
    SInt64 framesReadTotal = 0;
    size_t ablSize = offsetof(AudioBufferList, mBuffers) + sizeof(AudioBuffer) * channels;
    AudioBufferList *abl = (AudioBufferList *)calloc(1, ablSize);
    if (!abl) {
        free(ch0);
        free(ch1);
        ExtAudioFileDispose(extFile);
        if (accessing) [url stopAccessingSecurityScopedResource];
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:ENOMEM userInfo:nil];
        return NO;
    }
    abl->mNumberBuffers = channels;

    while (framesReadTotal < totalFrames) {
        UInt32 toRead = (UInt32)MIN((SInt64)chunkSize, totalFrames - framesReadTotal);
        abl->mBuffers[0].mNumberChannels = 1;
        abl->mBuffers[0].mDataByteSize = toRead * sizeof(float);
        abl->mBuffers[0].mData = ch0 + framesReadTotal;
        if (channels > 1) {
            abl->mBuffers[1].mNumberChannels = 1;
            abl->mBuffers[1].mDataByteSize = toRead * sizeof(float);
            abl->mBuffers[1].mData = ch1 + framesReadTotal;
        }
        UInt32 framesRead = toRead;
        status = ExtAudioFileRead(extFile, &framesRead, abl);
        if (status != noErr || framesRead == 0) {
            break;
        }
        framesReadTotal += framesRead;
    }

    free(abl);
    ExtAudioFileDispose(extFile);
    if (accessing) [url stopAccessingSecurityScopedResource];

    if (status != noErr || framesReadTotal <= 0) {
        free(ch0);
        free(ch1);
        if (error) {
            *error = [NSError errorWithDomain:@"com.samplerfft.loader" code:2 userInfo:@{NSLocalizedDescriptionKey: @"No audio frames decoded"}];
        }
        return NO;
    }

    const float *ptrs[2] = { ch0, ch1 };
    // Persist the real source reference, not just a display filename.
    const char *label = url.path.UTF8String;
    sfft_status_t st = sfft_load_pcm_planar(engine, ptrs, (int32_t)channels, (int64_t)framesReadTotal, fileFormat.mSampleRate, label);

    free(ch0);
    free(ch1);

    if (st != SFFT_OK) {
        if (error) {
            *error = [NSError errorWithDomain:@"com.samplerfft.loader" code:st userInfo:@{NSLocalizedDescriptionKey: @"Engine rejected decoded audio"}];
        }
        return NO;
    }
    return YES;
}

@end
