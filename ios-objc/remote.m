#import "remote.h"
#import "trackpad.h"

@interface RemoteView () <UITextFieldDelegate>
@end

@implementation RemoteView {
    NSMutableArray<UIView *> *_pages;
    NSMutableArray<NSDictionary *> *_commands;  // message sent by the button with this tag
    UITextField *_text;
    NSMutableArray<UIButton *> *_mods;  // Ctrl, Alt, Shift, Win
    NSMutableArray<UILabel *> *_notes;
    UISlider *_speed;
    UISegmentedControl *_volumeChoice;
    UIButton *_grab;
    UILabel *_padHint;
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
    page.delaysContentTouches = NO;
    page.alwaysBounceVertical = YES;  // so a swipe can always put the keyboard away
    page.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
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

// A page that fills the screen: the trackpad in it takes whatever height is left.
- (void)addFilledPage:(NSArray<UIView *> *)views {
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:views];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 10;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:self.topAnchor constant:4],
        [stack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-6],
        [stack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:8],
        [stack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-8],
    ]];
    [_pages addObject:stack];
}

- (TrackpadView *)pad {
    TrackpadView *pad = [TrackpadView new];
    __weak RemoteView *weakSelf = self;
    pad.send = ^(NSDictionary *message) { if (weakSelf.send) weakSelf.send(message); };
    [pad.heightAnchor constraintGreaterThanOrEqualToConstant:100].active = YES;
    return pad;
}

- (UILabel *)note {
    UILabel *note = [self hint:@" "];
    note.textAlignment = NSTextAlignmentCenter;
    [_notes addObject:note];
    return note;
}

- (void)showNote:(NSString *)text {
    for (UILabel *note in _notes) note.text = text;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    _pages = [NSMutableArray new];
    _commands = [NSMutableArray new];
    _mods = [NSMutableArray new];
    _notes = [NSMutableArray new];
    [self buildTrackpad];
    [self buildPointer];
    [self buildPresenter];
    [self buildKeys];
    return self;
}

- (void)showTab:(Tab)tab {
    [self setGrabbed:NO];
    for (NSUInteger i = 0; i < _pages.count; i++) _pages[i].hidden = (NSInteger)i + 1 != tab;
    [self endEditing:YES];
}

#pragma mark - Trackpad

- (void)buildTrackpad {
    _speed = [UISlider new];
    _speed.minimumValue = 0.4;
    _speed.maximumValue = 2.5;
    float saved = [NSUserDefaults.standardUserDefaults floatForKey:@"padSpeed"];
    _speed.value = saved > 0 ? saved : 1;
    [_speed addTarget:self action:@selector(speedChanged) forControlEvents:UIControlEventValueChanged];
    UILabel *speed = [self hint:@"Speed"];
    [speed setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *speedRow = [[UIStackView alloc] initWithArrangedSubviews:@[ speed, _speed ]];
    speedRow.spacing = 10;
    _padHint = [self hint:@"Tap: click. Two fingers: tap to right click, slide to scroll, pinch to zoom. "
                    "Move a window: with the pointer on its title bar, tap, then touch again and slide."];
    [self addFilledPage:@[
        _padHint,
        speedRow,
        [self pad],
        [self row:@[ [self button:@"Left" sends:@{@"button" : @"left"}], [self grabButton],
                     [self button:@"Right" sends:@{@"button" : @"right"}] ]],
    ]];
}

// Holds the left button down until tapped again, for moving windows.
- (UIButton *)grabButton {
    _grab = [self button:@"Grab"];
    [_grab addTarget:self action:@selector(grabTapped) forControlEvents:UIControlEventTouchUpInside];
    return _grab;
}

- (void)setGrabbed:(BOOL)on {
    if (_grab.selected == on) return;
    _grab.selected = on;
    [_grab setTitle:on ? @"Drop" : @"Grab" forState:UIControlStateNormal];
    _grab.backgroundColor = [UIColor.systemBlueColor colorWithAlphaComponent:on ? 0.55 : 0.15];
    if (self.send) self.send(@{@"button" : @"left", @"down" : @(on)});
}

- (void)grabTapped { [self setGrabbed:!_grab.selected]; }

- (void)speedChanged {
    [NSUserDefaults.standardUserDefaults setFloat:_speed.value forKey:@"padSpeed"];
}

#pragma mark - Pointer and presenter

// The left button stays down for as long as this does: aim, hold, move, let go.
- (UIButton *)holdButton {
    UIButton *hold = [self button:@"Hold to drag"];
    [hold.heightAnchor constraintEqualToConstant:88].active = YES;
    [hold addTarget:self action:@selector(holdDown) forControlEvents:UIControlEventTouchDown];
    [hold addTarget:self action:@selector(holdUp)
        forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    return hold;
}

- (void)holdDown { if (self.send) self.send(@{@"button" : @"left", @"down" : @YES}); }
- (void)holdUp { if (self.send) self.send(@{@"button" : @"left", @"down" : @NO}); }

- (void)buildPointer {
    _volumeChoice = [[UISegmentedControl alloc] initWithItems:@[ @"Volume: click", @"Volume: scroll" ]];
    _volumeChoice.selectedSegmentIndex = [NSUserDefaults.standardUserDefaults boolForKey:@"volumeScrolls"];
    [_volumeChoice addTarget:self action:@selector(volumeChoice) forControlEvents:UIControlEventValueChanged];
    [self addPage:@[
        [self hint:@"Hold the phone flat, screen up, top end pointing at the monitor, and aim it like a remote."],
        _volumeChoice,
        [self hint:@"Click: volume up is left click, volume down is right click."],
        [self note],
        [self row:@[ [self button:@"Left click" sends:@{@"cmd" : @"left_click"}],
                     [self button:@"Right click" sends:@{@"cmd" : @"right_click"}] ]],
        [self holdButton],
        [self button:@"Recenter: I'm pointing at the middle" sends:@{@"cmd" : @"recenter"}],
        [self button:@"Calibrate / capture this spot" sends:@{@"cmd" : @"calibrate"}],
        [self button:@"Scroll mode on / off" sends:@{@"cmd" : @"toggle_scroll"}],
        [self hint:@"The phone has its own calibration. Tap Calibrate, aim at the cursor, tap again, "
                    "and repeat for all four spots."],
    ]];
}

- (void)volumeChoice {
    [NSUserDefaults.standardUserDefaults setBool:_volumeChoice.selectedSegmentIndex == 1 forKey:@"volumeScrolls"];
}

// In landscape the pad needs the room the instructions take.
- (void)layoutSubviews {
    CGSize size = self.window.bounds.size;  // not ours, which the keyboard squashes
    _padHint.hidden = size.width > size.height;
    [super layoutSubviews];
}

- (void)buildPresenter {
    UIButton *next = [self button:@"Next slide" sends:@{@"key" : @"right"}];
    [next.heightAnchor constraintEqualToConstant:96].active = YES;
    TrackpadView *pad = [self pad];
    __weak RemoteView *weakSelf = self;
    pad.holdAction = ^(BOOL held) { if (weakSelf.pointing) weakSelf.pointing(held); };
    [self addFilledPage:@[
        next,
        [self button:@"Previous slide" sends:@{@"key" : @"left"}],
        [self row:@[ [self button:@"Start show" sends:@{@"key" : @"show_start"}],
                     [self button:@"From here" sends:@{@"key" : @"show_here"}] ]],
        [self button:@"Esc: end the show" sends:@{@"key" : @"esc"}],
        [self row:@[ [self button:@"Laser" sends:@{@"key" : @"laser"}],
                     [self button:@"Black screen" sends:@{@"key" : @"black_screen"}] ]],
        [self hint:@"Pad: tap to click, slide to move. Rest your finger until it turns red, then "
                    "move the phone to point."],
        pad,
        [self note],
    ]];
}

#pragma mark - Keyboard

- (UIButton *)key:(NSString *)title name:(NSString *)name {
    UIButton *button = [self button:title];
    button.accessibilityIdentifier = name;
    button.titleLabel.font = [UIFont boldSystemFontOfSize:16];
    [button addTarget:self action:@selector(keyTapped:) forControlEvents:UIControlEventTouchUpInside];
    return button;
}

- (NSArray<NSString *> *)heldModifiers {
    NSMutableArray *held = [NSMutableArray new];
    for (UIButton *mod in _mods)
        if (mod.selected) [held addObject:mod.accessibilityIdentifier];
    return held;
}

// Sends one key with whatever modifiers are lit, then lets them go.
- (void)press:(NSString *)name {
    if (self.send) self.send(@{@"key" : name, @"mods" : [self heldModifiers]});
    for (UIButton *mod in _mods) [self light:mod on:NO];
}

- (void)keyTapped:(UIButton *)button { [self press:button.accessibilityIdentifier]; }

- (void)light:(UIButton *)mod on:(BOOL)on {
    mod.selected = on;
    mod.backgroundColor = [UIColor.systemBlueColor colorWithAlphaComponent:on ? 0.55 : 0.15];
}

- (void)modTapped:(UIButton *)mod { [self light:mod on:!mod.selected]; }

- (void)buildKeys {
    _text = [UITextField new];
    _text.borderStyle = UITextBorderStyleRoundedRect;
    _text.placeholder = @"Type here, then Send";
    _text.returnKeyType = UIReturnKeySend;
    _text.delegate = self;
    [_text.heightAnchor constraintEqualToConstant:44].active = YES;
    UIButton *send = [self button:@"Send text"];
    [send addTarget:self action:@selector(sendText) forControlEvents:UIControlEventTouchUpInside];

    for (NSArray<NSString *> *each in @[ @[ @"Ctrl", @"ctrl" ], @[ @"Alt", @"alt" ], @[ @"Shift", @"shift" ],
                                         @[ @"Win", @"win" ] ]) {
        UIButton *mod = [self button:each[0]];
        mod.accessibilityIdentifier = each[1];
        [mod addTarget:self action:@selector(modTapped:) forControlEvents:UIControlEventTouchUpInside];
        [_mods addObject:mod];
    }
    NSMutableArray *views = [@[
        _text, send,
        [self hint:@"Light up Ctrl, Alt, Shift or Win, then tap a key (or type one letter and Send). "
                    "Text isn't encrypted: don't send passwords."],
        [self row:_mods],
    ] mutableCopy];
    NSArray *sections = @[
        @"",
        @[ @"Enter", @"enter", @"⌫", @"backspace", @"Delete", @"delete", @"Esc", @"esc" ],
        @[ @"Tab", @"tab", @"Home", @"home", @"End", @"end", @"PgUp", @"page_up", @"PgDn", @"page_down" ],
        @[ @"←", @"left", @"↑", @"up", @"↓", @"down", @"→", @"right" ],
        @"Editing",
        @[ @"Copy", @"copy", @"Paste", @"paste", @"Cut", @"cut" ],
        @[ @"Undo", @"undo", @"Redo", @"redo", @"Select all", @"select_all" ],
        @[ @"Save", @"save", @"Find", @"find", @"Back", @"back" ],
        @"Windows",
        @[ @"Run (Win+R)", @"run", @"Lock", @"lock", @"Task Manager", @"task_manager" ],
        @[ @"Explorer", @"explorer", @"Search", @"search", @"Settings", @"settings" ],
        @[ @"Switch app", @"switch_app", @"Task view", @"task_view", @"Desktop", @"desktop" ],
        @[ @"Start", @"start_menu", @"Close (Alt+F4)", @"close_window", @"Snip", @"snip" ],
        @[ @"Snap left", @"snap_left", @"Maximize", @"maximize", @"Minimize", @"minimize", @"Snap right", @"snap_right" ],
        @[ @"◀ Desktop", @"prev_desktop", @"Desktop ▶", @"next_desktop" ],
        @[ @"Clipboard", @"clipboard", @"Print screen", @"print_screen", @"Refresh", @"refresh" ],
        @[ @"New tab", @"new_tab", @"Close tab", @"close_tab" ],
        @"Function keys",
        @[ @"F1", @"f1", @"F2", @"f2", @"F3", @"f3", @"F4", @"f4", @"F5", @"f5", @"F6", @"f6" ],
        @[ @"F7", @"f7", @"F8", @"f8", @"F9", @"f9", @"F10", @"f10", @"F11", @"f11", @"F12", @"f12" ],
        @"Media",
        @[ @"Play/Pause", @"play_pause", @"Vol −", @"volume_down", @"Vol +", @"volume_up", @"Mute", @"mute" ],
    ];
    for (id section in sections) {
        if ([section isKindOfClass:NSString.class]) {
            if ([section length]) [views addObject:[self hint:section]];
            continue;
        }
        NSMutableArray *buttons = [NSMutableArray new];
        for (NSUInteger i = 0; i < [section count]; i += 2)
            [buttons addObject:[self key:section[i] name:section[i + 1]]];
        [views addObject:[self row:buttons]];
    }
    [views addObject:[self hint:@"Windows never lets an app send Ctrl+Alt+Del. Use Task Manager or Lock."]];
    [self addPage:views];
}

- (BOOL)textFieldShouldReturn:(UITextField *)field {
    [self sendText];
    [field resignFirstResponder];
    return YES;
}

// The PC accepts at most 100 characters in one message.
- (void)sendText {
    NSString *text = _text.text;
    // one letter or digit with Ctrl/Alt/Win lit is a shortcut, not typing
    if (text.length == 1 && [self heldModifiers].count
        && [@"abcdefghijklmnopqrstuvwxyz0123456789" containsString:text.lowercaseString]) {
        [self press:text.lowercaseString];
        _text.text = @"";
        return;
    }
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
