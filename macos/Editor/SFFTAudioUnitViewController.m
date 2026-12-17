#import "SFFTAudioUnitViewController.h"
#import "SFFTAudioUnit.h"
#import "SFFTEditorView.h"

@interface SFFTAudioUnitViewController () {
    SFFTAudioUnit *_audioUnit;
    SFFTEditorView *_editorView;
}
@end

@implementation SFFTAudioUnitViewController

- (void)loadView {
    NSRect frame = NSMakeRect(0, 0, 920, 620);
    _editorView = [[SFFTEditorView alloc] initWithFrame:frame audioUnit:_audioUnit];
    self.view = _editorView;
    self.preferredContentSize = frame.size;
}

- (AUAudioUnit *)createAudioUnitWithComponentDescription:(AudioComponentDescription)desc
                                                 error:(NSError **)error {
    _audioUnit = [[SFFTAudioUnit alloc] initWithComponentDescription:desc options:0 error:error];
    if (_audioUnit && _editorView) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self->_editorView attachAudioUnit:self->_audioUnit];
        });
    }
    return _audioUnit;
}

@end
