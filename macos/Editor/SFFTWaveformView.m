#import "SFFTWaveformView.h"
#import <QuartzCore/QuartzCore.h>
#import <math.h>

typedef NS_ENUM(NSInteger, SFFTDragTarget) {
    SFFTDragNone = 0,
    SFFTDragStartHandle,
    SFFTDragEndHandle,
    SFFTDragPlayhead,
};

@interface SFFTWaveformView () {
    NSMutableData *_minData;
    NSMutableData *_maxData;
    int32_t _bucketCount;
    SFFTDragTarget _dragTarget;
}
@end

@implementation SFFTWaveformView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        _regionStart = 0.0f;
        _regionEnd = 1.0f;
        _playheadNorm = 0.0f;
        self.wantsLayer = YES;
        self.layer.cornerRadius = 14.0;
        self.layer.masksToBounds = YES;
    }
    return self;
}

- (void)setPeaksMin:(const float *)minVals max:(const float *)maxVals count:(int32_t)count {
    if (!minVals || !maxVals || count <= 0) {
        [self clearPeaks];
        return;
    }
    _minData = [NSMutableData dataWithBytes:minVals length:(NSUInteger)count * sizeof(float)];
    _maxData = [NSMutableData dataWithBytes:maxVals length:(NSUInteger)count * sizeof(float)];
    _bucketCount = count;
    _hasSource = YES;
    [self setNeedsDisplay:YES];
}

- (void)clearPeaks {
    _minData = nil;
    _maxData = nil;
    _bucketCount = 0;
    _hasSource = NO;
    [self setNeedsDisplay:YES];
}

- (void)setPlayheadNorm:(float)playheadNorm {
    float clamped = fminf(fmaxf(playheadNorm, 0.0f), 1.0f);
    if (fabsf(_playheadNorm - clamped) > 0.0005f) {
        _playheadNorm = clamped;
        [self setNeedsDisplay:YES];
    }
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect bounds = self.bounds;
    CGFloat w = bounds.size.width;
    CGFloat h = bounds.size.height;

    // Dark translucent waveform backdrop
    [[NSColor colorWithCalibratedRed:0.06 green:0.08 blue:0.12 alpha:0.86] setFill];
    NSRectFill(bounds);

    // Subtle center line
    [[NSColor colorWithWhite:1.0 alpha:0.08] setStroke];
    NSBezierPath *midLine = [NSBezierPath bezierPath];
    [midLine moveToPoint:NSMakePoint(0, h * 0.5)];
    [midLine lineToPoint:NSMakePoint(w, h * 0.5)];
    [midLine setLineWidth:1.0];
    [midLine stroke];

    if (!_hasSource || _bucketCount <= 0) {
        NSDictionary *attrs = @{
            NSFontAttributeName: [NSFont systemFontOfSize:14 weight:NSFontWeightMedium],
            NSForegroundColorAttributeName: [NSColor colorWithWhite:1.0 alpha:0.45],
        };
        NSString *msg = @"Click Import to load a WAV, AIFF, M4A, or MP3 sample";
        NSSize sz = [msg sizeWithAttributes:attrs];
        [msg drawAtPoint:NSMakePoint((w - sz.width) * 0.5, (h - sz.height) * 0.5) withAttributes:attrs];
        return;
    }

    // Selected region highlight
    CGFloat rx0 = _regionStart * w;
    CGFloat rx1 = _regionEnd * w;
    [[NSColor colorWithCalibratedRed:0.25 green:0.65 blue:0.98 alpha:0.14] setFill];
    NSRectFill(NSMakeRect(rx0, 0, fmax(1.0, rx1 - rx0), h));

    // Waveform bars
    const float *mins = (const float *)_minData.bytes;
    const float *maxs = (const float *)_maxData.bytes;
    CGFloat midY = h * 0.5;
    CGFloat amp = h * 0.44;

    NSBezierPath *wavePath = [NSBezierPath bezierPath];
    for (int32_t i = 0; i < _bucketCount; i++) {
        CGFloat x = ((CGFloat)i + 0.5) * w / (CGFloat)_bucketCount;
        CGFloat y0 = midY + (CGFloat)mins[i] * amp;
        CGFloat y1 = midY + (CGFloat)maxs[i] * amp;
        if (y1 - y0 < 1.0) {
            y0 = midY - 0.5;
            y1 = midY + 0.5;
        }
        [wavePath moveToPoint:NSMakePoint(x, y0)];
        [wavePath lineToPoint:NSMakePoint(x, y1)];
    }
    [[NSColor colorWithCalibratedRed:0.48 green:0.84 blue:1.0 alpha:0.92] setStroke];
    [wavePath setLineWidth:fmax(1.0, w / (CGFloat)_bucketCount * 0.78)];
    [wavePath stroke];

    // Region handles
    [[NSColor colorWithCalibratedRed:0.35 green:0.82 blue:1.0 alpha:0.95] setFill];
    NSRectFill(NSMakeRect(rx0 - 1.5, 0, 3.0, h));
    NSRectFill(NSMakeRect(rx1 - 1.5, 0, 3.0, h));

    // Live playhead
    CGFloat px = _playheadNorm * w;
    [[NSColor colorWithCalibratedRed:1.0 green:0.42 blue:0.32 alpha:0.95] setFill];
    NSRectFill(NSMakeRect(px - 1.0, 0, 2.0, h));
}

- (void)mouseDown:(NSEvent *)event {
    if (!_hasSource) return;
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    CGFloat w = fmax(1.0, self.bounds.size.width);
    CGFloat norm = fmin(fmax(pt.x / w, 0.0), 1.0);

    CGFloat rx0 = _regionStart * w;
    CGFloat rx1 = _regionEnd * w;
    if (fabs(pt.x - rx0) < 10.0) {
        _dragTarget = SFFTDragStartHandle;
    } else if (fabs(pt.x - rx1) < 10.0) {
        _dragTarget = SFFTDragEndHandle;
    } else {
        _dragTarget = SFFTDragPlayhead;
        if (self.onSeekNorm) {
            self.onSeekNorm((float)norm);
        }
    }
}

- (void)mouseDragged:(NSEvent *)event {
    if (!_hasSource || _dragTarget == SFFTDragNone) return;
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    CGFloat w = fmax(1.0, self.bounds.size.width);
    float norm = (float)fmin(fmax(pt.x / w, 0.0), 1.0);

    if (_dragTarget == SFFTDragStartHandle) {
        _regionStart = fminf(norm, _regionEnd - 0.01f);
        if (self.onRegionChanged) self.onRegionChanged(_regionStart, _regionEnd);
        [self setNeedsDisplay:YES];
    } else if (_dragTarget == SFFTDragEndHandle) {
        _regionEnd = fmaxf(norm, _regionStart + 0.01f);
        if (self.onRegionChanged) self.onRegionChanged(_regionStart, _regionEnd);
        [self setNeedsDisplay:YES];
    } else if (_dragTarget == SFFTDragPlayhead) {
        if (self.onSeekNorm) self.onSeekNorm(norm);
    }
}

- (void)mouseUp:(NSEvent *)event {
    (void)event;
    _dragTarget = SFFTDragNone;
}

@end
