// Ideas taken from how Apple's trackpads behave: the pointer speeds up with the
// finger (precise when slow, far when fast), scrolling coasts after you let go,
// a click is felt, and three fingers drag.
#import "trackpad.h"
#import "applecurve.h"
#import <QuartzCore/QuartzCore.h>

typedef NS_ENUM(NSInteger, TwoFinger) { Undecided, Scrolling, Zooming };

@implementation TrackpadView {
    NSMutableSet<UITouch *> *_touches;
    NSUInteger _most;  // fingers used since the first one landed
    CGFloat _travel, _spread, _zoomRest;
    NSTimeInterval _began, _lastMove;
    CGPoint _moveRest, _scrollRest, _velocity;  // unsent fractions; scroll speed in points/s
    TwoFinger _two;
    BOOL _dragging, _holding;
    BOOL _tapDrag;  // this touch followed a tap closely: moving it drags
    NSTimeInterval _lastTap;
    CGPoint _tapAt;
    CGPoint _start;  // where the first finger landed
    CGFloat _away;  // furthest it has been from there
    NSTimer *_hold;
    CADisplayLink *_coast;
    UIImpactFeedbackGenerator *_click, *_grab;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    _touches = [NSMutableSet new];
    _click = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    _grab = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleRigid];
    self.multipleTouchEnabled = YES;
    self.backgroundColor = [UIColor.systemGrayColor colorWithAlphaComponent:0.18];
    self.layer.cornerRadius = 18;
    return self;
}

// Stops iOS using three fingers for undo and copy while on the pad.
- (UIEditingInteractionConfiguration)editingInteractionConfiguration {
    return UIEditingInteractionConfigurationNone;
}

- (void)emit:(NSDictionary *)message {
    if (self.send) self.send(message);
}

- (CGFloat)spreadNow {
    NSArray<UITouch *> *two = _touches.allObjects;
    if (two.count < 2) return 0;
    CGPoint a = [two[0] locationInView:self], b = [two[1] locationInView:self];
    return hypot(a.x - b.x, a.y - b.y);
}

- (void)drag:(BOOL)down {
    if (_dragging == down) return;
    _dragging = down;
    if (down) [_grab impactOccurred];
    self.backgroundColor = down ? [UIColor.systemBlueColor colorWithAlphaComponent:0.25]
                                : [UIColor.systemGrayColor colorWithAlphaComponent:0.18];
    [self emit:@{@"button" : @"left", @"down" : @(down)}];
}

#pragma mark - Touches

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self stopCoasting];
    if (!_touches.count) {
        _most = 0;
        _travel = 0;
        _away = 0;
        _start = [touches.anyObject locationInView:self];
        _two = Undecided;
        _tapDrag = !self.holdAction && event.timestamp - _lastTap < 0.3
            && hypot(_start.x - _tapAt.x, _start.y - _tapAt.y) < 45;
        _velocity = CGPointZero;
        _began = _lastMove = event.timestamp;
        _hold = [NSTimer scheduledTimerWithTimeInterval:0.4 target:self selector:@selector(held) userInfo:nil repeats:NO];
    }
    [_touches unionSet:touches];
    _most = MAX(_most, _touches.count);
    if (_touches.count > 1) [_hold invalidate];
    if (_touches.count == 2) _spread = [self spreadNow];
}

// A resting finger either picks up what is under the pointer, or starts holdAction.
// Fingers wobble, so what matters is how far it got, not how much it jittered.
- (void)held {
    if (_touches.count != 1 || _most != 1 || _away >= 14) return;
    if (!self.holdAction) {
        [self drag:YES];
        return;
    }
    _holding = YES;
    [_grab impactOccurred];
    self.backgroundColor = [UIColor.systemRedColor colorWithAlphaComponent:0.25];
    self.holdAction(YES);
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    CGPoint d = CGPointZero;
    for (UITouch *touch in touches) {
        CGPoint now = [touch locationInView:self], before = [touch previousLocationInView:self];
        d.x += (now.x - before.x) / _touches.count;
        d.y += (now.y - before.y) / _touches.count;
    }
    NSTimeInterval dt = MAX(event.timestamp - _lastMove, 1.0 / 240);
    _lastMove = event.timestamp;
    CGFloat distance = hypot(d.x, d.y);
    _travel += distance;
    if (_holding) return;  // the phone is the pointer now
    if (_touches.count < _most) return;  // lifting one of several shouldn't jump the pointer
    CGPoint at = [touches.anyObject locationInView:self];
    if (_touches.count == 1) _away = MAX(_away, hypot(at.x - _start.x, at.y - _start.y));
    if (_away >= 14) [_hold invalidate];
    if (_most == 1 && !_dragging && _away < 4) return;  // a wobble, not a movement

    if (_touches.count == 1) {
        [self move:d speed:distance / dt];
        // Tap, then touch again and slide, as on a laptop. The button goes down only
        // after the pointer has moved, or Windows would take it for a double click
        // and maximize the window.
        if (_tapDrag && _most == 1 && _away >= 8) [self drag:YES];
    } else if (_touches.count == 2) {
        CGFloat spread = [self spreadNow];
        if (_two == Undecided) {
            if (fabs(spread - _spread) > 20 && fabs(spread - _spread) > _travel * 1.5) _two = Zooming;
            else if (_travel > 6) _two = Scrolling;
            else return;
        }
        if (_two == Zooming) {
            _zoomRest += (spread - _spread) * 4;
            _spread = spread;
            if (fabs(_zoomRest) >= 30) {
                [self emit:@{@"zoom" : @((int)_zoomRest)}];
                _zoomRest -= (int)_zoomRest;
            }
        } else {
            _velocity = CGPointMake(0.6 * _velocity.x + 0.4 * d.x / dt, 0.6 * _velocity.y + 0.4 * d.y / dt);
            [self scroll:d speed:distance / dt];
        }
    } else if (_touches.count == 3 && _travel > 6) {
        [self drag:YES];
        [self move:d speed:distance / dt];
    }
}

- (void)finish:(NSSet<UITouch *> *)touches at:(NSTimeInterval)now cancelled:(BOOL)cancelled {
    [_touches minusSet:touches];
    if (_touches.count) return;
    [_hold invalidate];
    if (_holding) {
        _holding = NO;
        self.backgroundColor = [UIColor.systemGrayColor colorWithAlphaComponent:0.18];
        self.holdAction(NO);
    } else if (_dragging) {
        [self drag:NO];
    } else if (!cancelled && _travel < 10 && now - _began < 0.3) {
        if (_most > 2) return;
        [_click impactOccurred];
        [self emit:@{@"button" : _most == 2 ? @"right" : @"left"}];
        _lastTap = _most == 1 ? now : 0;
        _tapAt = _start;
    } else if (!cancelled && _two == Scrolling && now - _lastMove < 0.08
               && hypot(_velocity.x, _velocity.y) > 200) {
        _coast = [CADisplayLink displayLinkWithTarget:self selector:@selector(coast:)];
        [_coast addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    }
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self finish:touches at:event.timestamp cancelled:NO];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self finish:touches at:event.timestamp cancelled:YES];
}

#pragma mark - Pointer and scrolling

// Apple's published acceleration curve. An iPhone has about 153 points to the
// inch, and the curve is defined for a 400 counts-per-inch mouse.
- (void)move:(CGPoint)d speed:(CGFloat)speed {
    float chosen = [NSUserDefaults.standardUserDefaults floatForKey:@"padSpeed"];
    double slider = chosen > 0 ? chosen : 1;
    double counts = 400.0 / 153.0, velocity = MAX(speed * counts / 67.0, 0.05);
    double gain = counts * AppleGain(AppleCurve(MIN(3, MAX(0.125, 0.6875 * slider * slider))), velocity);
    _moveRest.x += d.x * gain;
    _moveRest.y += d.y * gain;
    int dx = (int)_moveRest.x, dy = (int)_moveRest.y;
    if (!dx && !dy) return;
    _moveRest.x -= dx;
    _moveRest.y -= dy;
    [self emit:@{@"move" : @[ @(dx), @(dy) ]}];
}

// Content follows the fingers, faster for faster swipes.
- (void)scroll:(CGPoint)d speed:(CGFloat)speed {
    CGFloat gain = 3 + MIN(speed / 250, 5);
    _scrollRest.x -= d.x * gain;
    _scrollRest.y += d.y * gain;
    int x = (int)_scrollRest.x, y = (int)_scrollRest.y;
    if (y) [self emit:@{@"scroll" : @(y)}];
    if (abs(x) > 2 && fabs(d.x) > fabs(d.y)) [self emit:@{@"hscroll" : @(x)}];
    _scrollRest.x -= x;
    _scrollRest.y -= y;
}

- (void)coast:(CADisplayLink *)link {
    CGFloat dt = link.duration, keep = pow(0.95, dt * 60);
    _velocity = CGPointMake(_velocity.x * keep, _velocity.y * keep);
    CGFloat speed = hypot(_velocity.x, _velocity.y);
    if (speed < 40 || !self.window) [self stopCoasting];
    else [self scroll:CGPointMake(_velocity.x * dt, _velocity.y * dt) speed:speed];
}

- (void)stopCoasting {
    [_coast invalidate];
    _coast = nil;
}

@end
