#import "SFFTEditorView.h"
#import "SFFTWaveformView.h"
#import <QuartzCore/QuartzCore.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <math.h>

@interface SFFTControlBinding : NSObject
@property (nonatomic, assign) uint64_t paramID;
@property (nonatomic, assign) float minVal;
@property (nonatomic, assign) float maxVal;
@property (nonatomic, assign) BOOL isLog;
@property (nonatomic, assign) BOOL isBool;
@property (nonatomic, assign) BOOL isIndexed;
@property (nonatomic, copy) NSString *unit;
@property (nonatomic, weak) NSControl *control;
@property (nonatomic, weak) NSTextField *valueLabel;
@end

@implementation SFFTControlBinding
@end

@interface SFFTEditorView () {
    __weak SFFTAudioUnit *_audioUnit;
    AUParameterObserverToken _observerToken;
    NSTimer *_telemetryTimer;
    BOOL _updatingFromHost;

    SFFTWaveformView *_waveformView;
    NSButton *_playPauseBtn;
    NSButton *_loopBtn;
    NSButton *_freezeBtn;
    NSTextField *_statusLabel;
    NSTextField *_meterLabel;

    NSMutableDictionary<NSNumber *, SFFTControlBinding *> *_bindings;
    dispatch_queue_t _fileQueue;
}
@end

@implementation SFFTEditorView

- (instancetype)initWithFrame:(NSRect)frameRect audioUnit:(SFFTAudioUnit *)audioUnit {
    self = [super initWithFrame:frameRect];
    if (self) {
        _bindings = [NSMutableDictionary dictionary];
        _fileQueue = dispatch_queue_create("com.samplerfft.editor.files", DISPATCH_QUEUE_SERIAL);
        [self buildUI];
        if (audioUnit) {
            [self attachAudioUnit:audioUnit];
        }
    }
    return self;
}

- (void)dealloc {
    [self detachAudioUnit];
}

- (NSGlassEffectView *)makeGlassCardWithCornerRadius:(CGFloat)radius {
    NSGlassEffectView *glass = [[NSGlassEffectView alloc] initWithFrame:NSZeroRect];
    glass.translatesAutoresizingMaskIntoConstraints = NO;
    glass.cornerRadius = radius;
    NSView *content = [[NSView alloc] initWithFrame:NSZeroRect];
    content.translatesAutoresizingMaskIntoConstraints = NO;
    glass.contentView = content;
    return glass;
}

- (NSTextField *)makeLabel:(NSString *)text size:(CGFloat)size weight:(NSFontWeight)weight alpha:(CGFloat)alpha {
    NSTextField *tf = [NSTextField labelWithString:text];
    tf.translatesAutoresizingMaskIntoConstraints = NO;
    tf.font = [NSFont systemFontOfSize:size weight:weight];
    tf.textColor = [NSColor.labelColor colorWithAlphaComponent:alpha];
    return tf;
}

- (NSButton *)makeActionButton:(NSString *)title target:(id)target action:(SEL)sel {
    NSButton *btn = [NSButton buttonWithTitle:title target:target action:sel];
    btn.translatesAutoresizingMaskIntoConstraints = NO;
    btn.bezelStyle = NSBezelStyleRounded;
    return btn;
}

- (void)addSliderRowTo:(NSView *)parent
                 title:(NSString *)title
               paramID:(uint64_t)paramID
                minVal:(float)minVal
                maxVal:(float)maxVal
                 isLog:(BOOL)isLog
             isIndexed:(BOOL)isIndexed
                  unit:(NSString *)unit
               anchorY:(NSLayoutYAxisAnchor *)topAnchor
                offset:(CGFloat)offset
            outBottom:(NSLayoutYAxisAnchor **)outBottom {
    NSTextField *lbl = [self makeLabel:title size:11 weight:NSFontWeightMedium alpha:0.82];
    NSTextField *valLbl = [self makeLabel:@"--" size:11 weight:NSFontWeightRegular alpha:0.75];
    valLbl.alignment = NSTextAlignmentRight;

    NSSlider *slider = [[NSSlider alloc] initWithFrame:NSZeroRect];
    slider.translatesAutoresizingMaskIntoConstraints = NO;
    slider.minValue = 0.0;
    slider.maxValue = 1.0;
    slider.continuous = YES;
    slider.accessibilityLabel = title;
    slider.target = self;
    slider.action = @selector(sliderChanged:);
    slider.tag = (NSInteger)paramID;

    [parent addSubview:lbl];
    [parent addSubview:valLbl];
    [parent addSubview:slider];

    [NSLayoutConstraint activateConstraints:@[
        [lbl.topAnchor constraintEqualToAnchor:topAnchor constant:offset],
        [lbl.leadingAnchor constraintEqualToAnchor:parent.leadingAnchor constant:12],
        [valLbl.centerYAnchor constraintEqualToAnchor:lbl.centerYAnchor],
        [valLbl.trailingAnchor constraintEqualToAnchor:parent.trailingAnchor constant:-12],
        [valLbl.widthAnchor constraintGreaterThanOrEqualToConstant:58],
        [slider.topAnchor constraintEqualToAnchor:lbl.bottomAnchor constant:2],
        [slider.leadingAnchor constraintEqualToAnchor:parent.leadingAnchor constant:12],
        [slider.trailingAnchor constraintEqualToAnchor:parent.trailingAnchor constant:-12],
    ]];

    SFFTControlBinding *b = [[SFFTControlBinding alloc] init];
    b.paramID = paramID;
    b.minVal = minVal;
    b.maxVal = maxVal;
    b.isLog = isLog;
    b.isIndexed = isIndexed;
    b.unit = unit;
    b.control = slider;
    b.valueLabel = valLbl;
    _bindings[@(paramID)] = b;

    if (outBottom) {
        *outBottom = slider.bottomAnchor;
    }
}

- (NSButton *)addBypassButtonTo:(NSView *)parent paramID:(uint64_t)paramID title:(NSString *)title {
    NSButton *btn = [NSButton checkboxWithTitle:title target:self action:@selector(toggleChanged:)];
    btn.translatesAutoresizingMaskIntoConstraints = NO;
    btn.tag = (NSInteger)paramID;
    [parent addSubview:btn];

    SFFTControlBinding *b = [[SFFTControlBinding alloc] init];
    b.paramID = paramID;
    b.minVal = 0.0f;
    b.maxVal = 1.0f;
    b.isBool = YES;
    b.control = btn;
    _bindings[@(paramID)] = b;
    return btn;
}

- (void)buildUI {
    self.wantsLayer = YES;
    CAGradientLayer *bg = [CAGradientLayer layer];
    bg.colors = @[
        (__bridge id)[NSColor colorWithCalibratedRed:0.06 green:0.09 blue:0.15 alpha:1.0].CGColor,
        (__bridge id)[NSColor colorWithCalibratedRed:0.09 green:0.14 blue:0.22 alpha:1.0].CGColor,
        (__bridge id)[NSColor colorWithCalibratedRed:0.05 green:0.07 blue:0.11 alpha:1.0].CGColor,
    ];
    bg.startPoint = CGPointMake(0.0, 1.0);
    bg.endPoint = CGPointMake(1.0, 0.0);
    bg.autoresizingMask = kCALayerWidthSizable | kCALayerHeightSizable;
    bg.frame = self.bounds;
    [self.layer addSublayer:bg];

    NSGlassEffectContainerView *rootContainer = [[NSGlassEffectContainerView alloc] initWithFrame:self.bounds];
    rootContainer.translatesAutoresizingMaskIntoConstraints = NO;
    rootContainer.spacing = 12.0;
    [self addSubview:rootContainer];

    NSView *root = [[NSView alloc] initWithFrame:NSZeroRect];
    root.translatesAutoresizingMaskIntoConstraints = NO;
    rootContainer.contentView = root;

    [NSLayoutConstraint activateConstraints:@[
        [rootContainer.topAnchor constraintEqualToAnchor:self.topAnchor],
        [rootContainer.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
        [rootContainer.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [rootContainer.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
    ]];

    // 1. Top Liquid Glass Transport Bar
    NSGlassEffectView *transportGlass = [self makeGlassCardWithCornerRadius:14.0];
    [root addSubview:transportGlass];
    NSView *tc = transportGlass.contentView;

    NSButton *importBtn = [self makeActionButton:@"Import" target:self action:@selector(importClicked:)];
    _playPauseBtn = [self makeActionButton:@"Play" target:self action:@selector(playPauseClicked:)];
    NSButton *rewindBtn = [self makeActionButton:@"Rewind" target:self action:@selector(rewindClicked:)];
    _loopBtn = [self makeActionButton:@"Loop" target:self action:@selector(toggleChanged:)];
    _loopBtn.buttonType = NSButtonTypePushOnPushOff;
    _loopBtn.tag = 9;
    _freezeBtn = [self makeActionButton:@"Freeze" target:self action:@selector(toggleChanged:)];
    _freezeBtn.buttonType = NSButtonTypePushOnPushOff;
    _freezeBtn.tag = 3;
    NSButton *exportBtn = [self makeActionButton:@"Export WAV" target:self action:@selector(exportClicked:)];
    _statusLabel = [self makeLabel:@"No sample loaded" size:12 weight:NSFontWeightMedium alpha:0.78];

    SFFTControlBinding *loopBind = [[SFFTControlBinding alloc] init];
    loopBind.paramID = 9; loopBind.isBool = YES; loopBind.control = _loopBtn;
    _bindings[@(9)] = loopBind;
    SFFTControlBinding *freezeBind = [[SFFTControlBinding alloc] init];
    freezeBind.paramID = 3; freezeBind.isBool = YES; freezeBind.control = _freezeBtn;
    _bindings[@(3)] = freezeBind;

    for (NSView *v in @[importBtn, _playPauseBtn, rewindBtn, _loopBtn, _freezeBtn, _statusLabel, exportBtn]) {
        [tc addSubview:v];
    }

    [NSLayoutConstraint activateConstraints:@[
        [transportGlass.topAnchor constraintEqualToAnchor:root.topAnchor constant:16],
        [transportGlass.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:16],
        [transportGlass.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-16],
        [transportGlass.heightAnchor constraintEqualToConstant:48],

        [importBtn.leadingAnchor constraintEqualToAnchor:tc.leadingAnchor constant:12],
        [importBtn.centerYAnchor constraintEqualToAnchor:tc.centerYAnchor],
        [_playPauseBtn.leadingAnchor constraintEqualToAnchor:importBtn.trailingAnchor constant:8],
        [_playPauseBtn.centerYAnchor constraintEqualToAnchor:tc.centerYAnchor],
        [rewindBtn.leadingAnchor constraintEqualToAnchor:_playPauseBtn.trailingAnchor constant:8],
        [rewindBtn.centerYAnchor constraintEqualToAnchor:tc.centerYAnchor],
        [_loopBtn.leadingAnchor constraintEqualToAnchor:rewindBtn.trailingAnchor constant:8],
        [_loopBtn.centerYAnchor constraintEqualToAnchor:tc.centerYAnchor],
        [_freezeBtn.leadingAnchor constraintEqualToAnchor:_loopBtn.trailingAnchor constant:8],
        [_freezeBtn.centerYAnchor constraintEqualToAnchor:tc.centerYAnchor],

        [exportBtn.trailingAnchor constraintEqualToAnchor:tc.trailingAnchor constant:-12],
        [exportBtn.centerYAnchor constraintEqualToAnchor:tc.centerYAnchor],
        [_statusLabel.leadingAnchor constraintEqualToAnchor:_freezeBtn.trailingAnchor constant:14],
        [_statusLabel.trailingAnchor constraintLessThanOrEqualToAnchor:exportBtn.leadingAnchor constant:-12],
        [_statusLabel.centerYAnchor constraintEqualToAnchor:tc.centerYAnchor],
    ]];

    // 2. Center Waveform View
    _waveformView = [[SFFTWaveformView alloc] initWithFrame:NSZeroRect];
    _waveformView.translatesAutoresizingMaskIntoConstraints = NO;
    __weak typeof(self) weakSelf = self;
    _waveformView.onRegionChanged = ^(float startNorm, float endNorm) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || !strongSelf->_audioUnit) return;
        AUParameter *pStart = [strongSelf->_audioUnit.parameterTree parameterWithAddress:7];
        AUParameter *pEnd = [strongSelf->_audioUnit.parameterTree parameterWithAddress:8];
        [pStart setValue:startNorm originator:nil];
        [pEnd setValue:endNorm originator:nil];
    };
    _waveformView.onSeekNorm = ^(float normPos) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || !strongSelf->_audioUnit) return;
        [strongSelf->_audioUnit sendTransportCommand:SFFT_CMD_SEEK_NORM arg:(double)normPos];
    };
    [root addSubview:_waveformView];

    [NSLayoutConstraint activateConstraints:@[
        [_waveformView.topAnchor constraintEqualToAnchor:transportGlass.bottomAnchor constant:12],
        [_waveformView.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:16],
        [_waveformView.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-16],
        [_waveformView.heightAnchor constraintGreaterThanOrEqualToConstant:190],
    ]];

    // 3. Primary Stretch / Window / Output Liquid Glass Bar
    NSGlassEffectView *mainGlass = [self makeGlassCardWithCornerRadius:14.0];
    [root addSubview:mainGlass];
    NSView *mc = mainGlass.contentView;

    NSView *colStretch = [[NSView alloc] initWithFrame:NSZeroRect];
    NSView *colWindow = [[NSView alloc] initWithFrame:NSZeroRect];
    NSView *colOutput = [[NSView alloc] initWithFrame:NSZeroRect];
    for (NSView *col in @[colStretch, colWindow, colOutput]) {
        col.translatesAutoresizingMaskIntoConstraints = NO;
        [mc addSubview:col];
    }

    [self addSliderRowTo:colStretch title:@"Stretch" paramID:2 minVal:1.0f maxVal:1024.0f isLog:YES isIndexed:NO unit:@"x" anchorY:colStretch.topAnchor offset:8 outBottom:nil];
    [self addSliderRowTo:colWindow title:@"FFT Window" paramID:4 minVal:0.0f maxVal:6.0f isLog:NO isIndexed:YES unit:@"" anchorY:colWindow.topAnchor offset:8 outBottom:nil];
    [self addSliderRowTo:colOutput title:@"Output Gain" paramID:0 minVal:-60.0f maxVal:12.0f isLog:NO isIndexed:NO unit:@"dB" anchorY:colOutput.topAnchor offset:8 outBottom:nil];

    _meterLabel = [self makeLabel:@"L: -inf  R: -inf" size:10 weight:NSFontWeightRegular alpha:0.65];
    [colOutput addSubview:_meterLabel];
    [NSLayoutConstraint activateConstraints:@[
        [_meterLabel.bottomAnchor constraintEqualToAnchor:colOutput.bottomAnchor constant:-4],
        [_meterLabel.trailingAnchor constraintEqualToAnchor:colOutput.trailingAnchor constant:-12],
    ]];

    [NSLayoutConstraint activateConstraints:@[
        [mainGlass.topAnchor constraintEqualToAnchor:_waveformView.bottomAnchor constant:12],
        [mainGlass.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:16],
        [mainGlass.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-16],
        [mainGlass.heightAnchor constraintEqualToConstant:66],

        [colStretch.topAnchor constraintEqualToAnchor:mc.topAnchor],
        [colStretch.bottomAnchor constraintEqualToAnchor:mc.bottomAnchor],
        [colStretch.leadingAnchor constraintEqualToAnchor:mc.leadingAnchor],
        [colWindow.topAnchor constraintEqualToAnchor:mc.topAnchor],
        [colWindow.bottomAnchor constraintEqualToAnchor:mc.bottomAnchor],
        [colWindow.leadingAnchor constraintEqualToAnchor:colStretch.trailingAnchor],
        [colWindow.widthAnchor constraintEqualToAnchor:colStretch.widthAnchor],
        [colOutput.topAnchor constraintEqualToAnchor:mc.topAnchor],
        [colOutput.bottomAnchor constraintEqualToAnchor:mc.bottomAnchor],
        [colOutput.leadingAnchor constraintEqualToAnchor:colWindow.trailingAnchor],
        [colOutput.trailingAnchor constraintEqualToAnchor:mc.trailingAnchor],
        [colOutput.widthAnchor constraintEqualToAnchor:colStretch.widthAnchor],
    ]];

    // 4. Bottom 4-Card Liquid Glass FX Rack: Filter | Reverb | Delay | Saturation
    NSGlassEffectView *filterCard = [self makeGlassCardWithCornerRadius:16.0];
    NSGlassEffectView *reverbCard = [self makeGlassCardWithCornerRadius:16.0];
    NSGlassEffectView *delayCard = [self makeGlassCardWithCornerRadius:16.0];
    NSGlassEffectView *satCard = [self makeGlassCardWithCornerRadius:16.0];

    for (NSGlassEffectView *card in @[filterCard, reverbCard, delayCard, satCard]) {
        [root addSubview:card];
    }

    [NSLayoutConstraint activateConstraints:@[
        [filterCard.topAnchor constraintEqualToAnchor:mainGlass.bottomAnchor constant:12],
        [filterCard.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-16],
        [filterCard.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:16],
        [filterCard.heightAnchor constraintEqualToConstant:210],

        [reverbCard.topAnchor constraintEqualToAnchor:filterCard.topAnchor],
        [reverbCard.bottomAnchor constraintEqualToAnchor:filterCard.bottomAnchor],
        [reverbCard.leadingAnchor constraintEqualToAnchor:filterCard.trailingAnchor constant:12],
        [reverbCard.widthAnchor constraintEqualToAnchor:filterCard.widthAnchor],

        [delayCard.topAnchor constraintEqualToAnchor:filterCard.topAnchor],
        [delayCard.bottomAnchor constraintEqualToAnchor:filterCard.bottomAnchor],
        [delayCard.leadingAnchor constraintEqualToAnchor:reverbCard.trailingAnchor constant:12],
        [delayCard.widthAnchor constraintEqualToAnchor:filterCard.widthAnchor],

        [satCard.topAnchor constraintEqualToAnchor:filterCard.topAnchor],
        [satCard.bottomAnchor constraintEqualToAnchor:filterCard.bottomAnchor],
        [satCard.leadingAnchor constraintEqualToAnchor:delayCard.trailingAnchor constant:12],
        [satCard.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-16],
        [satCard.widthAnchor constraintEqualToAnchor:filterCard.widthAnchor],
    ]];

    // Populate Filter Card
    {
        NSView *c = filterCard.contentView;
        NSTextField *hdr = [self makeLabel:@"FILTER" size:12 weight:NSFontWeightBold alpha:0.95];
        NSButton *byp = [self addBypassButtonTo:c paramID:20 title:@"Bypass"];
        [c addSubview:hdr];
        [NSLayoutConstraint activateConstraints:@[
            [hdr.topAnchor constraintEqualToAnchor:c.topAnchor constant:12],
            [hdr.leadingAnchor constraintEqualToAnchor:c.leadingAnchor constant:12],
            [byp.centerYAnchor constraintEqualToAnchor:hdr.centerYAnchor],
            [byp.trailingAnchor constraintEqualToAnchor:c.trailingAnchor constant:-12],
        ]];
        NSLayoutYAxisAnchor *y = hdr.bottomAnchor;
        [self addSliderRowTo:c title:@"Cutoff" paramID:22 minVal:20.0f maxVal:20000.0f isLog:YES isIndexed:NO unit:@"Hz" anchorY:y offset:10 outBottom:&y];
        [self addSliderRowTo:c title:@"Resonance" paramID:23 minVal:0.5f maxVal:10.0f isLog:NO isIndexed:NO unit:@"Q" anchorY:y offset:10 outBottom:&y];
        [self addSliderRowTo:c title:@"Mode (LP / HP)" paramID:21 minVal:0.0f maxVal:1.0f isLog:NO isIndexed:YES unit:@"" anchorY:y offset:10 outBottom:nil];
    }

    // Populate Reverb Card
    {
        NSView *c = reverbCard.contentView;
        NSTextField *hdr = [self makeLabel:@"REVERB" size:12 weight:NSFontWeightBold alpha:0.95];
        NSButton *byp = [self addBypassButtonTo:c paramID:50 title:@"Bypass"];
        [c addSubview:hdr];
        [NSLayoutConstraint activateConstraints:@[
            [hdr.topAnchor constraintEqualToAnchor:c.topAnchor constant:12],
            [hdr.leadingAnchor constraintEqualToAnchor:c.leadingAnchor constant:12],
            [byp.centerYAnchor constraintEqualToAnchor:hdr.centerYAnchor],
            [byp.trailingAnchor constraintEqualToAnchor:c.trailingAnchor constant:-12],
        ]];
        NSLayoutYAxisAnchor *y = hdr.bottomAnchor;
        [self addSliderRowTo:c title:@"Size" paramID:51 minVal:0.0f maxVal:1.0f isLog:NO isIndexed:NO unit:@"%" anchorY:y offset:8 outBottom:&y];
        [self addSliderRowTo:c title:@"Decay" paramID:52 minVal:0.2f maxVal:20.0f isLog:YES isIndexed:NO unit:@"s" anchorY:y offset:6 outBottom:&y];
        [self addSliderRowTo:c title:@"Damping" paramID:53 minVal:0.0f maxVal:1.0f isLog:NO isIndexed:NO unit:@"%" anchorY:y offset:6 outBottom:&y];
        [self addSliderRowTo:c title:@"Mix" paramID:54 minVal:0.0f maxVal:1.0f isLog:NO isIndexed:NO unit:@"%" anchorY:y offset:6 outBottom:nil];
    }

    // Populate Delay Card
    {
        NSView *c = delayCard.contentView;
        NSTextField *hdr = [self makeLabel:@"DELAY" size:12 weight:NSFontWeightBold alpha:0.95];
        NSButton *byp = [self addBypassButtonTo:c paramID:40 title:@"Bypass"];
        [c addSubview:hdr];
        [NSLayoutConstraint activateConstraints:@[
            [hdr.topAnchor constraintEqualToAnchor:c.topAnchor constant:12],
            [hdr.leadingAnchor constraintEqualToAnchor:c.leadingAnchor constant:12],
            [byp.centerYAnchor constraintEqualToAnchor:hdr.centerYAnchor],
            [byp.trailingAnchor constraintEqualToAnchor:c.trailingAnchor constant:-12],
        ]];
        NSLayoutYAxisAnchor *y = hdr.bottomAnchor;
        [self addSliderRowTo:c title:@"Time" paramID:41 minVal:1.0f maxVal:4000.0f isLog:YES isIndexed:NO unit:@"ms" anchorY:y offset:10 outBottom:&y];
        [self addSliderRowTo:c title:@"Feedback" paramID:42 minVal:0.0f maxVal:0.95f isLog:NO isIndexed:NO unit:@"%" anchorY:y offset:10 outBottom:&y];
        [self addSliderRowTo:c title:@"Mix" paramID:43 minVal:0.0f maxVal:1.0f isLog:NO isIndexed:NO unit:@"%" anchorY:y offset:10 outBottom:nil];
    }

    // Populate Saturation Card
    {
        NSView *c = satCard.contentView;
        NSTextField *hdr = [self makeLabel:@"SATURATION" size:12 weight:NSFontWeightBold alpha:0.95];
        NSButton *byp = [self addBypassButtonTo:c paramID:30 title:@"Bypass"];
        [c addSubview:hdr];
        [NSLayoutConstraint activateConstraints:@[
            [hdr.topAnchor constraintEqualToAnchor:c.topAnchor constant:12],
            [hdr.leadingAnchor constraintEqualToAnchor:c.leadingAnchor constant:12],
            [byp.centerYAnchor constraintEqualToAnchor:hdr.centerYAnchor],
            [byp.trailingAnchor constraintEqualToAnchor:c.trailingAnchor constant:-12],
        ]];
        NSLayoutYAxisAnchor *y = hdr.bottomAnchor;
        [self addSliderRowTo:c title:@"Drive" paramID:31 minVal:0.0f maxVal:36.0f isLog:NO isIndexed:NO unit:@"dB" anchorY:y offset:14 outBottom:&y];
        [self addSliderRowTo:c title:@"Mix" paramID:32 minVal:0.0f maxVal:1.0f isLog:NO isIndexed:NO unit:@"%" anchorY:y offset:14 outBottom:nil];
    }
}

- (void)attachAudioUnit:(SFFTAudioUnit *)audioUnit {
    [self detachAudioUnit];
    _audioUnit = audioUnit;
    if (!audioUnit) return;

    [self syncAllControlsFromAU];
    [self refreshWaveformPeaks];

    __weak typeof(self) weakSelf = self;
    _observerToken = [audioUnit.parameterTree tokenByAddingParameterObserver:^(AUParameterAddress address, AUValue value) {
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (strongSelf) {
                [strongSelf updateControlForParamID:(uint64_t)address physicalValue:(float)value];
            }
        });
    }];

    _telemetryTimer = [NSTimer scheduledTimerWithTimeInterval:(1.0 / 30.0)
                                                       repeats:YES
                                                         block:^(NSTimer * _Nonnull timer) {
        (void)timer;
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (strongSelf) {
            [strongSelf pollTelemetry];
        }
    }];
}

- (void)detachAudioUnit {
    [_telemetryTimer invalidate];
    _telemetryTimer = nil;
    if (_audioUnit && _observerToken) {
        [_audioUnit.parameterTree removeParameterObserver:_observerToken];
        _observerToken = nil;
    }
    _audioUnit = nil;
}

- (void)syncAllControlsFromAU {
    SFFTAudioUnit *au = _audioUnit;
    if (!au) return;
    for (NSNumber *key in _bindings) {
        AUParameter *p = [au.parameterTree parameterWithAddress:(AUParameterAddress)key.unsignedLongLongValue];
        if (p) {
            [self updateControlForParamID:key.unsignedLongLongValue physicalValue:p.value];
        }
    }
    [self updateControlForParamID:7 physicalValue:[au.parameterTree parameterWithAddress:7].value];
    [self updateControlForParamID:8 physicalValue:[au.parameterTree parameterWithAddress:8].value];
}

- (void)updateControlForParamID:(uint64_t)paramID physicalValue:(float)val {
    if (paramID == 7 || paramID == 8) {
        if (paramID == 7) _waveformView.regionStart = val;
        else _waveformView.regionEnd = val;
        [_waveformView setNeedsDisplay:YES];
        return;
    }
    SFFTControlBinding *b = _bindings[@(paramID)];
    if (!b || !b.control) return;

    _updatingFromHost = YES;
    if (b.isBool) {
        ((NSButton *)b.control).state = (val >= 0.5f) ? NSControlStateValueOn : NSControlStateValueOff;
    } else {
        float norm = 0.0f;
        if (b.isLog && b.minVal > 0 && b.maxVal > b.minVal) {
            norm = logf(fmaxf(val, b.minVal) / b.minVal) / logf(b.maxVal / b.minVal);
        } else if (b.maxVal > b.minVal) {
            norm = (val - b.minVal) / (b.maxVal - b.minVal);
        }
        ((NSSlider *)b.control).doubleValue = fminf(fmaxf(norm, 0.0f), 1.0f);
        b.valueLabel.stringValue = [self formatValue:val forBinding:b];
    }
    _updatingFromHost = NO;
}

- (NSString *)formatValue:(float)val forBinding:(SFFTControlBinding *)b {
    if (b.paramID == 4) {
        static const int fftSizes[7] = {2048, 4096, 8192, 16384, 32768, 65536, 131072};
        int idx = (int)roundf(val);
        if (idx < 0) idx = 0;
        if (idx > 6) idx = 6;
        return [NSString stringWithFormat:@"%d", fftSizes[idx]];
    }
    if (b.paramID == 21) {
        return val >= 0.5f ? @"HP" : @"LP";
    }
    if ([b.unit isEqualToString:@"%"]) {
        return [NSString stringWithFormat:@"%.0f%%", val * 100.0f];
    }
    if ([b.unit isEqualToString:@"Hz"] && val >= 1000.0f) {
        return [NSString stringWithFormat:@"%.1f kHz", val * 0.001f];
    }
    return [NSString stringWithFormat:@"%.1f %@", val, b.unit ?: @""];
}

- (void)sliderChanged:(NSSlider *)sender {
    if (_updatingFromHost || !_audioUnit) return;
    uint64_t paramID = (uint64_t)sender.tag;
    SFFTControlBinding *b = _bindings[@(paramID)];
    if (!b) return;

    float norm = (float)sender.doubleValue;
    float phys = b.minVal;
    if (b.isLog && b.minVal > 0) {
        phys = b.minVal * powf(b.maxVal / b.minVal, norm);
    } else {
        phys = b.minVal + norm * (b.maxVal - b.minVal);
    }
    if (b.isIndexed) {
        phys = roundf(phys);
    }
    b.valueLabel.stringValue = [self formatValue:phys forBinding:b];

    AUParameter *p = [_audioUnit.parameterTree parameterWithAddress:(AUParameterAddress)paramID];
    [p setValue:phys originator:_observerToken];
}

- (void)toggleChanged:(NSButton *)sender {
    if (_updatingFromHost || !_audioUnit) return;
    uint64_t paramID = (uint64_t)sender.tag;
    float val = (sender.state == NSControlStateValueOn) ? 1.0f : 0.0f;
    AUParameter *p = [_audioUnit.parameterTree parameterWithAddress:(AUParameterAddress)paramID];
    [p setValue:val originator:_observerToken];
}

- (void)importClicked:(id)sender {
    (void)sender;
    if (!_audioUnit) return;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.allowsMultipleSelection = NO;
    panel.canChooseDirectories = NO;
    if (@available(macOS 12.0, *)) {
        panel.allowedContentTypes = @[UTTypeAudio];
    }
    NSWindow *win = self.window;
    [panel beginSheetModalForWindow:win completionHandler:^(NSModalResponse result) {
        if (result == NSModalResponseOK && panel.URL) {
            SFFTAudioUnit *au = self->_audioUnit;
            NSURL *url = panel.URL;
            self->_statusLabel.stringValue = @"Importing…";
            dispatch_async(self->_fileQueue, ^{
                NSError *err = nil;
                BOOL ok = [au loadAudioFileAtURL:url error:&err];
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (self->_audioUnit != au) return;
                    self->_statusLabel.stringValue = ok ? url.lastPathComponent : (err.localizedDescription ?: @"Import failed");
                    if (ok) [self refreshWaveformPeaks];
                });
            });
        }
    }];
}

- (void)playPauseClicked:(id)sender {
    (void)sender;
    if (!_audioUnit) return;
    sfft_telemetry_t tel = {0};
    [_audioUnit copyTelemetry:&tel];
    if (tel.transport_state == 2) {
        [_audioUnit sendTransportCommand:SFFT_CMD_PAUSE arg:0.0];
    } else {
        [_audioUnit sendTransportCommand:SFFT_CMD_PLAY arg:0.0];
    }
}

- (void)rewindClicked:(id)sender {
    (void)sender;
    [_audioUnit sendTransportCommand:SFFT_CMD_REWIND arg:0.0];
}

- (void)exportClicked:(id)sender {
    (void)sender;
    if (!_audioUnit) return;
    NSSavePanel *panel = [NSSavePanel savePanel];
    panel.nameFieldStringValue = @"SamplerFFT_Export.wav";
    if (@available(macOS 12.0, *)) {
        panel.allowedContentTypes = @[UTTypeWAV];
    }
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse result) {
        if (result == NSModalResponseOK && panel.URL) {
            SFFTAudioUnit *au = self->_audioUnit;
            NSURL *url = panel.URL;
            self->_statusLabel.stringValue = @"Exporting…";
            dispatch_async(self->_fileQueue, ^{
                NSError *err = nil;
                BOOL ok = [au exportWAVToURL:url durationSeconds:15.0 error:&err];
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (self->_audioUnit != au) return;
                    self->_statusLabel.stringValue = ok ? @"Exported WAV (15s + tail)" : (err.localizedDescription ?: @"Export failed");
                });
            });
        }
    }];
}

- (void)refreshWaveformPeaks {
    if (!_audioUnit) return;
    float pmin[512], pmax[512];
    int32_t actual = 0;
    if ([_audioUnit copyWaveformPeaksMin:pmin max:pmax buckets:512 actual:&actual] && actual > 0) {
        [_waveformView setPeaksMin:pmin max:pmax count:actual];
    }
}

- (void)pollTelemetry {
    if (!_audioUnit) return;
    sfft_telemetry_t tel = {0};
    if (![_audioUnit copyTelemetry:&tel]) return;

    _playPauseBtn.title = (tel.transport_state == 2) ? @"Pause" : @"Play";
    if (tel.has_source && tel.source_total_frames > 0) {
        float norm = (float)tel.source_frame / (float)tel.source_total_frames;
        _waveformView.playheadNorm = norm;
    }

    float dbL = tel.peak_left > 1e-6f ? 20.0f * log10f(tel.peak_left) : -96.0f;
    float dbR = tel.peak_right > 1e-6f ? 20.0f * log10f(tel.peak_right) : -96.0f;
    _meterLabel.stringValue = [NSString stringWithFormat:@"L: %.0f dB  R: %.0f dB", dbL, dbR];
}

@end
