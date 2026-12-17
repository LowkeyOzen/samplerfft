#import <AppKit/AppKit.h>
#import "SFFTAudioUnit.h"

NS_ASSUME_NONNULL_BEGIN

@interface SFFTEditorView : NSView

- (instancetype)initWithFrame:(NSRect)frameRect audioUnit:(nullable SFFTAudioUnit *)audioUnit;
- (void)attachAudioUnit:(SFFTAudioUnit *)audioUnit;
- (void)detachAudioUnit;

@end

NS_ASSUME_NONNULL_END
