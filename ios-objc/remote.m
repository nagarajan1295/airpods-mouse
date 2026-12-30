#import "remote.h"

@implementation RemoteView {
    NSMutableArray<UIView *> *_pages;
    NSMutableArray<NSDictionary *> *_commands;  // message sent by the button with this tag
    UITextField *_text;
    CGPoint _last, _rest;  // trackpad: last finger position, unsent fraction
    CGFloat _scrollRest;
}

#pragma mark - Building blocks

- (UIButton *)button:(NSString *)title {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:title forState:UIControlStateNormal];
    button.titleLabel.font = [UIFont boldSystemFontOfSize:18];
    button.titleLabel.adjustsFontSizeToFitWidth = YES;
    button.backgroundColor = [UIColor.systemBlueColor colorWithAlphaComponent:0.15];
    button.layer.cornerRadius = 12;
    [button.heightAnchor constraintGreaterThanOrEqualToConstant:52].active = YES;
    return button;
}

- (UIButton *)button:(NSString *)title sends:(NSDictionary *)message {
    UIButton *button = [self button:title];
    button.tag = _commands.count;
    [_commands addObject:message];
    [button addTarget:self action:@selector(tapped:) forControlEvents:UIControlEventTouchUpInside];
    return button;
}

- (void)tapped:(UIButton *)button {
    if (self.send) self.send(_commands[button.tag]);
}

- (UIStackView *)row:(NSArray<UIView *> *)views {
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:views];
    row.spacing = 10;
    row.distribution = UIStackViewDistributionFillEqually;
    return row;
}

- (UILabel *)hint:(NSString *)text {
    UILabel *label = [UILabel new];
    label.text = text;
    label.numberOfLines = 0;
    label.textColor = UIColor.secondaryLabelColor;
    label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCallout];
    return label;
}

// A page is a scrollable column, so nothing is cut off on a small phone.
- (void)addPage:(NSArray<UIView *> *)views {
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:views];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 12;
    UIScrollView *page = [UIScrollView new];
    [page addSubview:stack];
    [self addSubview:page];
    page.translatesAutoresizingMaskIntoConstraints = NO;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[
        [page.topAnchor constraintEqualToAnchor:self.topAnchor],
        [page.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
        [page.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [page.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:page.contentLayoutGuide.topAnchor constant:12],
        [stack.bottomAnchor constraintEqualToAnchor:page.contentLayoutGuide.bottomAnchor constant:-12],
        [stack.leadingAnchor constraintEqualToAnchor:page.contentLayoutGuide.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:page.contentLayoutGuide.trailingAnchor constant:-16],
        [stack.widthAnchor constraintEqualToAnchor:page.frameLayoutGuide.widthAnchor constant:-32],
    ]];
    [_pages addObject:page];
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    _pages = [NSMutableArray new];
    _commands = [NSMutableArray new];
    [self buildTrackpad];
    [self buildPointer];
    [self buildPresenter];
    [self buildKeys];
    return self;
}

- (void)showTab:(Tab)tab {
    for (NSUInteger i = 0; i < _pages.count; i++) _pages[i].hidden = (NSInteger)i + 1 != tab;
    [self endEditing:YES];
}

#pragma mark - Trackpad

- (void)buildTrackpad {
    UIView *pad = [UIView new];
    pad.backgroundColor = [UIColor.systemGrayColor colorWithAlphaComponent:0.18];
    pad.layer.cornerRadius = 18;
    [pad.heightAnchor constraintEqualToConstant:420].active = YES;
    UITapGestureRecognizer *one = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(oneTap)];
    UITapGestureRecognizer *two = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(twoTap)];
    two.numberOfTouchesRequired = 2;
    UIPanGestureRecognizer *move = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(move:)];
    move.maximumNumberOfTouches = 1;
    UIPanGestureRecognizer *scroll = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(scroll:)];
    scroll.minimumNumberOfTouches = 2;
    UILongPressGestureRecognizer *drag = [[UILongPressGestureRecognizer alloc] initWithTarget:self
                                                                                       action:@selector(drag:)];
    drag.minimumPressDuration = 0.35;
    for (UIGestureRecognizer *gesture in @[ one, two, move, scroll, drag ]) [pad addGestureRecognizer:gesture];
    [self addPage:@[
        pad,
        [self row:@[ [self button:@"Left" sends:@{@"button" : @"left"}],
                     [self button:@"Right" sends:@{@"button" : @"right"}] ]],
        [self hint:@"Tap: click. Two-finger tap: right click. Two fingers: scroll. Hold, then move: drag."],
    ]];
}

- (void)oneTap { if (self.send) self.send(@{@"button" : @"left"}); }
- (void)twoTap { if (self.send) self.send(@{@"button" : @"right"}); }

// Faster swipes travel further, like a laptop trackpad.
- (void)moveBy:(CGPoint)delta speed:(CGFloat)speed {
    CGFloat gain = 1.3 + MIN(speed / 500.0, 2.5);
    _rest.x += delta.x * gain;
    _rest.y += delta.y * gain;
    int dx = (int)_rest.x, dy = (int)_rest.y;
    if (!dx && !dy) return;
    _rest.x -= dx;
    _rest.y -= dy;
    if (self.send) self.send(@{@"move" : @[ @(dx), @(dy) ]});
}

- (void)move:(UIPanGestureRecognizer *)pan {
    CGPoint delta = [pan translationInView:pan.view], v = [pan velocityInView:pan.view];
    [pan setTranslation:CGPointZero inView:pan.view];
    [self moveBy:delta speed:hypot(v.x, v.y)];
}

- (void)scroll:(UIPanGestureRecognizer *)pan {
    _scrollRest += [pan translationInView:pan.view].y * 5;  // content follows the fingers
    [pan setTranslation:CGPointZero inView:pan.view];
    int amount = (int)_scrollRest;
    if (!amount) return;
    _scrollRest -= amount;
    if (self.send) self.send(@{@"scroll" : @(amount)});
}

- (void)drag:(UILongPressGestureRecognizer *)press {
    CGPoint at = [press locationInView:press.view];
    if (press.state == UIGestureRecognizerStateBegan) {
        _last = at;
        press.view.backgroundColor = [UIColor.systemBlueColor colorWithAlphaComponent:0.25];
        if (self.send) self.send(@{@"button" : @"left", @"down" : @YES});
    } else if (press.state == UIGestureRecognizerStateChanged) {
        [self moveBy:CGPointMake(at.x - _last.x, at.y - _last.y) speed:0];
        _last = at;
    } else {
        press.view.backgroundColor = [UIColor.systemGrayColor colorWithAlphaComponent:0.18];
        if (self.send) self.send(@{@"button" : @"left", @"down" : @NO});
    }
}

#pragma mark - Pointer and presenter

- (void)buildPointer {
    [self addPage:@[
        [self hint:@"Hold the phone flat, screen up, top end pointing at the monitor, and aim it like a remote. "
                    "Volume buttons scroll."],
        [self row:@[ [self button:@"Left click" sends:@{@"cmd" : @"left_click"}],
                     [self button:@"Right click" sends:@{@"cmd" : @"right_click"}] ]],
        [self button:@"Recenter: I'm pointing at the middle" sends:@{@"cmd" : @"recenter"}],
        [self button:@"Calibrate / capture this spot" sends:@{@"cmd" : @"calibrate"}],
        [self button:@"Scroll mode on / off" sends:@{@"cmd" : @"toggle_scroll"}],
        [self hint:@"The phone has its own calibration. Tap Calibrate, aim at the cursor, tap again, "
                    "and repeat for all four spots."],
    ]];
}

- (void)buildPresenter {
    UIButton *next = [self button:@"Next slide" sends:@{@"key" : @"right"}];
    [next.heightAnchor constraintGreaterThanOrEqualToConstant:150].active = YES;
    UIButton *point = [self button:@"Hold to point"];
    [point.heightAnchor constraintGreaterThanOrEqualToConstant:90].active = YES;
    [point addTarget:self action:@selector(pointDown) forControlEvents:UIControlEventTouchDown];
    [point addTarget:self action:@selector(pointUp)
        forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    [self addPage:@[
        next,
        [self button:@"Previous slide" sends:@{@"key" : @"left"}],
        point,
        [self row:@[ [self button:@"Laser (Ctrl+L)" sends:@{@"key" : @"laser"}],
                     [self button:@"Click" sends:@{@"button" : @"left"}] ]],
        [self row:@[ [self button:@"Start show" sends:@{@"key" : @"show_start"}],
                     [self button:@"From here" sends:@{@"key" : @"show_here"}] ]],
        [self row:@[ [self button:@"Black screen" sends:@{@"key" : @"black_screen"}],
                     [self button:@"End show" sends:@{@"key" : @"esc"}] ]],
        [self hint:@"Volume up: next slide. Volume down: previous."],
    ]];
}

- (void)pointDown { if (self.pointing) self.pointing(YES); }
- (void)pointUp { if (self.pointing) self.pointing(NO); }

#pragma mark - Keyboard

- (void)buildKeys {
    _text = [UITextField new];
    _text.borderStyle = UITextBorderStyleRoundedRect;
    _text.placeholder = @"Type here, then Send";
    [_text.heightAnchor constraintEqualToConstant:44].active = YES;
    UIButton *send = [self button:@"Send text"];
    [send addTarget:self action:@selector(sendText) forControlEvents:UIControlEventTouchUpInside];

    NSMutableArray *views = [@[
        _text, send, [self hint:@"Text isn't encrypted on the network. Don't send passwords."]
    ] mutableCopy];
    NSArray<NSArray<NSArray<NSString *> *> *> *rows = @[
        @[ @[ @"Enter", @"enter" ], @[ @"⌫", @"backspace" ], @[ @"Tab", @"tab" ], @[ @"Esc", @"esc" ] ],
        @[ @[ @"←", @"left" ], @[ @"↑", @"up" ], @[ @"↓", @"down" ], @[ @"→", @"right" ] ],
        @[ @[ @"Copy", @"copy" ], @[ @"Paste", @"paste" ], @[ @"Cut", @"cut" ] ],
        @[ @[ @"Undo", @"undo" ], @[ @"Redo", @"redo" ], @[ @"Select all", @"select_all" ] ],
        @[ @[ @"Save", @"save" ], @[ @"Find", @"find" ], @[ @"Back", @"back" ] ],
        @[ @[ @"New tab", @"new_tab" ], @[ @"Close tab", @"close_tab" ] ],
        @[ @[ @"Switch app", @"switch_app" ], @[ @"Desktop", @"desktop" ], @[ @"Start", @"start_menu" ] ],
        @[ @[ @"Play/Pause", @"play_pause" ], @[ @"Vol −", @"volume_down" ], @[ @"Vol +", @"volume_up" ],
           @[ @"Mute", @"mute" ] ],
    ];
    for (NSArray<NSArray<NSString *> *> *row in rows) {
        NSMutableArray *buttons = [NSMutableArray new];
        for (NSArray<NSString *> *key in row)
            [buttons addObject:[self button:key[0] sends:@{@"key" : key[1]}]];
        [views addObject:[self row:buttons]];
    }
    [self addPage:views];
}

// The PC accepts at most 100 characters in one message.
- (void)sendText {
    NSString *text = _text.text;
    NSUInteger start = 0;
    while (start < text.length && self.send) {
        NSRange part = NSMakeRange(start, MIN((NSUInteger)50, text.length - start));
        part = [text rangeOfComposedCharacterSequencesForRange:part];  // don't split an emoji
        self.send(@{@"text" : [text substringWithRange:part]});
        start = NSMaxRange(part);
    }
    _text.text = @"";
}

@end
