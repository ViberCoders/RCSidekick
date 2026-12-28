// FullShot, the half that runs inside apps: scrolls the page from the top, pictures each
// screenful as it really appears, and stitches them into one tall image.
#import <UIKit/UIKit.h>
#import <notify.h>
#import "Names.h"
#import <unistd.h>

static const CGFloat kPartHeight = 15000; // points in one picture; longer pages carry on in another
static const CGFloat kRepeat = 100;       // shown again at the start of the next picture
static const CGFloat kOverlap = 120;      // between screenfuls: hides pinned headers, lines up the seam
static const int kMaxParts = 20;          // endless feeds have no bottom
static BOOL busy, stopAsked;

@interface FSCapture : NSObject
@end

@implementation FSCapture {
    UIWindow *_window;
    UIScrollView *_scroll;
    CGContextRef _canvas;
    CGSize _screen;
    CGFloat _scale, _y, _delay, _topHeight;
    CGFloat _lastBandBottom, _lastPosition, _lastOrigin, _endHeight;
    CGPoint _oldOffset;
    BOOL _inverted, _oldIndicator;
    UIImage *_last;
    NSData *_lastGray;
    NSMutableArray<UIView *> *_hidden;
    int _topTries, _endTries, _parts;
    NSString *_bundle;
}

static NSArray<UIWindow *> *Windows(void) {
    NSMutableArray *windows = [NSMutableArray array];
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class] || scene.activationState == UISceneActivationStateBackground) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            NSString *kind = NSStringFromClass(window.class);
            if (window.hidden || window.alpha < 0.01) continue;
            if ([kind containsString:@"Keyboard"] || [kind containsString:@"TextEffects"]) continue;
            [windows addObject:window];
        }
    }
    if (!windows.count && UIApplication.sharedApplication.keyWindow) [windows addObject:UIApplication.sharedApplication.keyWindow];
    [windows sortUsingComparator:^NSComparisonResult(UIWindow *a, UIWindow *b) {
        return a.windowLevel < b.windowLevel ? NSOrderedAscending : a.windowLevel > b.windowLevel ? NSOrderedDescending : NSOrderedSame;
    }];
    return windows;
}

// The vertically scrolling view that takes up most of the screen.
static void FindScroll(UIView *view, UIScrollView **best, CGFloat *bestArea) {
    if (view.hidden || view.alpha < 0.01) return;
    if ([view isKindOfClass:UIScrollView.class]) {
        UIScrollView *scroll = (UIScrollView *)view;
        UIEdgeInsets inset = scroll.adjustedContentInset;
        if (scroll.contentSize.height + inset.top + inset.bottom > scroll.bounds.size.height + 1) {
            CGRect visible = CGRectIntersection([scroll convertRect:scroll.bounds toView:nil], UIScreen.mainScreen.bounds);
            CGFloat area = CGRectIsNull(visible) ? 0 : visible.size.width * visible.size.height;
            // Later views are drawn on top, so they win a tie (a sheet over a page).
            if (visible.size.height > 120 && area >= *bestArea) { *best = scroll; *bestArea = area; }
        }
    }
    for (UIView *child in view.subviews) FindScroll(child, best, bestArea);
}

// The A-Z strip down the side of a list would otherwise repeat on every screenful. Apple's
// has "TableViewIndex" in its name; ones added by tweaks are found by their shape.
- (void)hideIndexIn:(UIView *)view {
    if (view.hidden) return;
    CGRect place = [view convertRect:view.bounds toView:nil];
    BOOL strip = place.size.width > 0 && place.size.width <= 44 && place.size.height >= 200 &&
        (CGRectGetMaxX(place) >= _screen.width - 12 || place.origin.x <= 12);
    if ([NSStringFromClass(view.class) containsString:@"TableViewIndex"] || (strip && ![view isKindOfClass:UIScrollView.class])) {
        view.hidden = YES;
        [_hidden addObject:view];
        return;
    }
    for (UIView *child in view.subviews) [self hideIndexIn:child];
}

- (UIImage *)picture {
    if (_scroll) for (UIWindow *window in Windows()) [self hideIndexIn:window];
    UIGraphicsBeginImageContextWithOptions(_screen, YES, _scale);
    for (UIWindow *window in Windows()) [window drawViewHierarchyInRect:window.frame afterScreenUpdates:NO];
    UIImage *image = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return image;
}

// One grey byte per pixel, top row first, for comparing two pictures.
- (NSData *)gray:(UIImage *)image {
    size_t width = CGImageGetWidth(image.CGImage), height = CGImageGetHeight(image.CGImage);
    NSMutableData *data = [NSMutableData dataWithLength:width * height];
    CGColorSpaceRef space = CGColorSpaceCreateDeviceGray();
    CGContextRef context = CGBitmapContextCreate(data.mutableBytes, width, height, 8, width, space, (CGBitmapInfo)kCGImageAlphaNone);
    CGContextDrawImage(context, CGRectMake(0, 0, width, height), image.CGImage);
    CGContextRelease(context);
    CGColorSpaceRelease(space);
    return data;
}

// How far (in points) the new picture really is from where the scroll position says it should be,
// found by matching the last rows already captured.
- (CGFloat)correction:(NSData *)gray expected:(CGFloat)expected top:(CGFloat)bandTop {
    long width = lround(_screen.width * _scale), height = lround(_screen.height * _scale);
    long rows = lround(40 * _scale), reach = lround(60 * _scale);
    long was = lround(_lastBandBottom * _scale) - rows, now = lround(expected * _scale) - rows;
    long right = width - lround(30 * _scale); // leave out anything floating at the edge
    if (was < 0 || was + rows > height || (long)_lastGray.length < width * height || (long)gray.length < width * height) return 0;
    const uint8_t *a = _lastGray.bytes, *b = gray.bytes;
    double best = 1e9, bestDifference = 1e9;
    long bestShift = 0;
    for (long shift = -reach; shift <= reach; shift++) {
        long start = now + shift;
        if (start < lround(bandTop * _scale) || start + rows > height) continue;
        long sum = 0, count = 0;
        for (long row = 0; row < rows; row += 2) {
            const uint8_t *p = a + (was + row) * width, *q = b + (start + row) * width;
            for (long x = 0; x < right; x += 3) { sum += labs((long)p[x] - q[x]); count++; }
        }
        double difference = (double)sum / MAX(count, 1);
        // Between equally good matches (identical rows), take the nearest.
        double score = difference + labs(shift) * 0.01;
        if (score < best) { best = score; bestDifference = difference; bestShift = shift; }
    }
    return bestDifference < 12 ? bestShift / _scale : 0;
}

// "Visual" positions count down from the top of the page as seen. Some chat apps flip
// their list upside down, so this differs from the scroll view's own offset there.
- (CGFloat)topInset { return _inverted ? _scroll.adjustedContentInset.bottom : _scroll.adjustedContentInset.top; }
- (CGFloat)bottomInset { return _inverted ? _scroll.adjustedContentInset.top : _scroll.adjustedContentInset.bottom; }
- (CGFloat)position {
    CGFloat y = _scroll.contentOffset.y;
    return _inverted ? _scroll.contentSize.height - y - _scroll.bounds.size.height : y;
}
- (void)setPosition:(CGFloat)position {
    CGFloat y = _inverted ? _scroll.contentSize.height - position - _scroll.bounds.size.height : position;
    [_scroll setContentOffset:CGPointMake(_scroll.contentOffset.x, y) animated:NO];
}
- (void)moveTo:(CGFloat)position {
    CGFloat last = _scroll.contentSize.height + [self bottomInset] - _scroll.bounds.size.height;
    [self setPosition:MAX(-[self topInset], MIN(position, last))];
}

- (CGFloat)snap:(CGFloat)value { return round(value * _scale) / _scale; }
- (CGFloat)originY { return [self snap:[_scroll.superview convertPoint:_scroll.frame.origin toView:nil].y]; }
- (CGFloat)bandTop { return [self snap:MAX(0, [self originY] + [self topInset])]; }
- (CGFloat)bandBottom { return [self snap:MIN(_screen.height, [self originY] + _scroll.bounds.size.height - [self bottomInset])]; }

- (void)after:(CGFloat)seconds do:(SEL)next {
    notify_post(FSName("tick", _bundle).UTF8String); // still working
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) { [self finish]; return; }
        IMP method = [self methodForSelector:next];
        ((void (*)(id, SEL))method)(self, next);
    });
}

- (void)start:(NSString *)bundle {
    _bundle = bundle;
    _screen = UIScreen.mainScreen.bounds.size;
    _scale = UIScreen.mainScreen.scale;
    _hidden = [NSMutableArray array];
    stopAsked = NO;
    UIApplication.sharedApplication.idleTimerDisabled = YES;
    CGFloat area = 0;
    UIScrollView *found = nil;
    for (UIWindow *window in Windows()) {
        [window endEditing:YES];
        FindScroll(window, &found, &area);
    }
    _scroll = found;
    _window = found.window;
    _window.userInteractionEnabled = NO;
    if (!_scroll) { [self after:0.3 do:@selector(screenOnly)]; return; }

    CGFloat here = [_scroll convertPoint:CGPointMake(0, _scroll.bounds.origin.y) toView:nil].y;
    CGFloat below = [_scroll convertPoint:CGPointMake(0, _scroll.bounds.origin.y + 100) toView:nil].y;
    _inverted = below < here;
    _oldOffset = _scroll.contentOffset;
    _oldIndicator = _scroll.showsVerticalScrollIndicator;
    _scroll.showsVerticalScrollIndicator = NO;
    // Web pages draw in another process and need longer to fill in.
    _delay = [NSStringFromClass(_scroll.class) hasPrefix:@"WK"] ? 0.6 : 0.4;
    [self goToTop];
}

- (void)screenOnly {
    [self startPart];
    [self add:[self picture] from:0 to:_screen.height];
    [self savePart];
    [self finish];
}

// Pull past the top first: that is what brings a large title back.
- (void)goToTop {
    _topHeight = _scroll.contentSize.height;
    [self setPosition:-[self topInset] - 150];
    [self after:0.3 do:@selector(settleTop)];
}
- (void)settleTop {
    [self setPosition:-[self topInset]];
    [self after:0.9 do:@selector(checkTop)];
}
// Reaching the top can load more (older messages); go again, but not forever.
- (void)checkTop {
    if (!stopAsked && _scroll.contentSize.height > _topHeight + 1 && ++_topTries < 4) { [self goToTop]; return; }
    [self setPosition:-[self topInset]];
    [self after:_delay do:@selector(first)];
}

- (BOOL)startPart {
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    size_t width = _screen.width * _scale, height = (kPartHeight + _screen.height) * _scale;
    _canvas = CGBitmapContextCreate(NULL, width, height, 8, 0, space, kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(space);
    if (!_canvas) return NO;
    CGContextTranslateCTM(_canvas, 0, height);
    CGContextScaleCTM(_canvas, _scale, -_scale);
    _y = 0;
    return YES;
}

// Adds the rows of a picture between two heights to the bottom of the current part.
- (void)add:(UIImage *)image from:(CGFloat)top to:(CGFloat)bottom {
    if (!_canvas || bottom <= top) return;
    UIGraphicsPushContext(_canvas);
    CGContextSaveGState(_canvas);
    CGContextClipToRect(_canvas, CGRectMake(0, _y, _screen.width, bottom - top));
    [image drawAtPoint:CGPointMake(0, _y - top)];
    CGContextRestoreGState(_canvas);
    UIGraphicsPopContext();
    _y += bottom - top;
}

- (void)savePart {
    if (!_canvas) return;
    notify_post(FSName("tick", _bundle).UTF8String);
    @autoreleasepool {
        CGImageRef all = CGBitmapContextCreateImage(_canvas);
        CGImageRef used = all ? CGImageCreateWithImageInRect(all, CGRectMake(0, 0, _screen.width * _scale, round(_y * _scale))) : NULL;
        if (used) {
            NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:FSFile(_bundle, _parts + 1)];
            UIImage *result = [UIImage imageWithCGImage:used scale:_scale orientation:UIImageOrientationUp];
            if ([UIImagePNGRepresentation(result) writeToFile:path atomically:YES]) _parts++;
        }
        CGImageRelease(used);
        CGImageRelease(all);
    }
    CGContextRelease(_canvas);
    _canvas = NULL;
}

- (void)remember:(UIImage *)image gray:(NSData *)gray {
    _last = image;
    _lastGray = gray;
    _lastBandBottom = [self bandBottom];
    _lastPosition = [self position];
    _lastOrigin = [self originY];
}

- (void)first {
    if (![self startPart]) { [self finish]; return; }
    UIImage *image = [self picture];
    [self add:image from:0 to:[self bandBottom]];
    [self remember:image gray:[self gray:image]];
    [self next];
}

- (void)next {
    if (stopAsked || _parts >= kMaxParts) { [self bottom]; return; }
    CGFloat before = [self position];
    [self moveTo:before + MAX(60, [self bandBottom] - [self bandTop] - kOverlap)];
    if ([self position] - before < 1) { [self end]; return; }
    [self after:_delay do:@selector(take)];
}

- (void)take {
    if (stopAsked) { [self bottom]; return; }
    UIImage *image = [self picture];
    NSData *gray = [self gray:image];
    CGFloat origin = [self originY], top = [self bandTop], bottom = [self bandBottom];
    // Where the first row not yet captured should be in this picture.
    CGFloat from = [self snap:_lastBandBottom - ([self position] - _lastPosition) + (origin - _lastOrigin)];
    from = MAX(top, from + [self correction:gray expected:from top:top]);
    if (bottom - from < 1) { [self end]; return; }
    if (_y + bottom - from > kPartHeight) {
        [self savePart];
        if (_parts >= kMaxParts || ![self startPart]) { [self finish]; return; }
        from = MAX(top, from - kRepeat);
    }
    [self add:image from:from to:bottom];
    [self remember:image gray:gray];
    _endTries = 0;
    [self next];
}

// It looks like the bottom, but lists often grow once you get there. Wait and look again.
- (void)end {
    if (stopAsked || (_endTries >= 3)) { [self bottom]; return; }
    _endTries++;
    _endHeight = _scroll.contentSize.height;
    [self after:1.0 do:@selector(lookAgain)];
}
- (void)lookAgain {
    if (_scroll.contentSize.height > _endHeight + 1) _endTries = 0;
    [self next];
}

// Whatever sits under the list (tab bar, message box) goes on once, at the end.
- (void)bottom {
    [self add:_last from:_lastBandBottom to:_screen.height];
    [self savePart];
    [self finish];
}

- (void)finish {
    if (_scroll) {
        [_scroll setContentOffset:_oldOffset animated:NO];
        _scroll.showsVerticalScrollIndicator = _oldIndicator;
    }
    for (UIView *view in _hidden) view.hidden = NO;
    _window.userInteractionEnabled = YES;
    UIApplication.sharedApplication.idleTimerDisabled = NO;
    if (_canvas) CGContextRelease(_canvas);
    _canvas = NULL;
    // The number of pictures travels with the "done" notification.
    static int doneToken;
    if (!doneToken) notify_register_check(FSName("done", _bundle).UTF8String, &doneToken);
    notify_set_state(doneToken, _parts);
    notify_post((_parts ? FSName("done", _bundle) : FSName("failed", _bundle)).UTF8String);
    busy = NO;
}
@end

static void Listen(NSString *bundle) {
    static BOOL listening;
    static int loadedToken;
    if (listening) return;
    int token = 0;
    uint32_t status = notify_register_dispatch(FSName("go", bundle).UTF8String, &token, dispatch_get_main_queue(), ^(int ignored) {
        Log([NSString stringWithFormat:@"app: asked to capture %@", bundle]);
        if (busy) return;
        busy = YES;
        notify_post(FSName("started", bundle).UTF8String);
        [[FSCapture new] start:bundle];
    });
    listening = status == NOTIFY_STATUS_OK;
    int stopToken = 0;
    notify_register_dispatch(FSName("stop", bundle).UTF8String, &stopToken, dispatch_get_main_queue(), ^(int ignored) { stopAsked = YES; });
    if (listening && notify_register_check(FSName("loaded", bundle).UTF8String, &loadedToken) == NOTIFY_STATUS_OK)
        notify_set_state(loadedToken, getpid());
    Log([NSString stringWithFormat:@"app: FullShot ready in %@ (%u)", bundle, status]);
}

__attribute__((constructor)) static void Start(void) {
    @autoreleasepool {
        NSString *bundle = NSBundle.mainBundle.bundleIdentifier;
        // Apps only: not SpringBoard, extensions or background programs.
        if (!bundle || [bundle isEqualToString:@"com.apple.springboard"] || ![NSBundle.mainBundle.bundlePath hasSuffix:@".app"]) return;
        // Listen once the app is up and running, not while it is still being loaded.
        dispatch_async(dispatch_get_main_queue(), ^{ Listen(bundle); });
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            Listen(bundle);
        }];
    }
}
