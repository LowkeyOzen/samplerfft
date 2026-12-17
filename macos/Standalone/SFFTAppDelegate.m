#import "SFFTAppDelegate.h"
#import "SFFTAudioUnit.h"
#import "SFFTEditorView.h"
#import <AVFoundation/AVFoundation.h>

@interface SFFTAppDelegate () {
    NSWindow *_window;
    AVAudioEngine *_audioEngine;
    AVAudioUnit *_avAudioUnit;
    SFFTAudioUnit *_sfftAU;
    SFFTEditorView *_editorView;
}
@end

@implementation SFFTAppDelegate

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;

    AudioComponentDescription desc = {
        .componentType = kAudioUnitType_Effect,
        .componentSubType = 'sfft',
        .componentManufacturer = 'SFFT',
        .componentFlags = 0,
        .componentFlagsMask = 0,
    };

    [AUAudioUnit registerSubclass:[SFFTAudioUnit class]
           asComponentDescription:desc
                             name:@"SamplerFFT: SamplerFFT"
                          version:65536];

    _audioEngine = [[AVAudioEngine alloc] init];

    [AVAudioUnit instantiateWithComponentDescription:desc
                                             options:0
                                   completionHandler:^(__kindof AVAudioUnit * _Nullable audioUnit, NSError * _Nullable error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (error || !audioUnit) {
                NSLog(@"Failed to instantiate SamplerFFT AU: %@", error);
                return;
            }
            self->_avAudioUnit = audioUnit;
            self->_sfftAU = (SFFTAudioUnit *)audioUnit.AUAudioUnit;

            [self->_audioEngine attachNode:audioUnit];
            AVAudioFormat *deviceFormat = [self->_audioEngine.outputNode outputFormatForBus:0];
            AVAudioFormat *fmt = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:deviceFormat.sampleRate channels:MIN(deviceFormat.channelCount, 2)];
            NSError *formatError = nil;
            if (![self->_sfftAU.inputBusses[0] setFormat:fmt error:&formatError]) {
                NSLog(@"Failed to configure input format: %@", formatError);
                return;
            }
            [self->_audioEngine connect:audioUnit to:self->_audioEngine.mainMixerNode format:fmt];

            NSError *startErr = nil;
            if (![self->_audioEngine startAndReturnError:&startErr]) {
                NSLog(@"Failed to start AVAudioEngine: %@", startErr);
            }

            [self openMainWindow];
        });
    }];
}

- (void)openMainWindow {
    NSRect frame = NSMakeRect(0, 0, 960, 660);
    NSWindowStyleMask style = NSWindowStyleMaskTitled
                            | NSWindowStyleMaskClosable
                            | NSWindowStyleMaskMiniaturizable
                            | NSWindowStyleMaskResizable
                            | NSWindowStyleMaskFullSizeContentView;
    _window = [[NSWindow alloc] initWithContentRect:frame
                                          styleMask:style
                                            backing:NSBackingStoreBuffered
                                              defer:NO];
    _window.title = @"SamplerFFT";
    _window.titlebarAppearsTransparent = YES;
    _window.contentMinSize = NSMakeSize(820, 620);

    _editorView = [[SFFTEditorView alloc] initWithFrame:frame audioUnit:_sfftAU];
    _window.contentView = _editorView;
    [_window center];
    [_window makeKeyAndOrderFront:nil];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender {
    (void)sender;
    return YES;
}

- (void)applicationWillTerminate:(NSNotification *)notification {
    (void)notification;
    [_editorView detachAudioUnit];
    [_audioEngine stop];
}

@end
