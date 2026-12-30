// Objective-C port of ios/AirPodsMouse/*.swift by the upstream author, so the app
// can be compiled on Windows. Same behaviour, same UDP packets.
#import <AVFoundation/AVFoundation.h>
#import <CoreMotion/CoreMotion.h>
#import <MediaPlayer/MediaPlayer.h>
#import <UIKit/UIKit.h>
#include <arpa/inet.h>
#include <netdb.h>
#include <sys/socket.h>
#include <unistd.h>
#import "remote.h"

// What a press or tap can do, and what each one does until changed.
static NSArray<NSString *> *ActionIds(void) {
    return @[ @"left_click", @"right_click", @"double_click", @"toggle_scroll", @"recenter", @"pause", @"none" ];
}
static NSArray<NSString *> *ActionNames(void) {
    return @[ @"Left click", @"Right click", @"Double-click", @"Mouse / scroll mode", @"Recenter", @"Pause", @"Nothing" ];
}
static NSArray<NSString *> *GestureKeys(void) { return @[ @"press1", @"press2", @"press3", @"tap2", @"tap3" ]; }
static NSArray<NSString *> *GestureNames(void) {
    return @[ @"Press once", @"Press twice", @"Press three times", @"Double tap", @"Triple tap" ];
}
static NSArray<NSString *> *GestureDefaults(void) {
    return @[ @"left_click", @"right_click", @"toggle_scroll", @"double_click", @"toggle_scroll" ];
}

static NSArray<NSString *> *SliderNames(void) {
    return @[ @"sensitivity", @"scroll_speed", @"buffer", @"assist", @"flick_angle", @"flick_speed" ];
}

@interface MouseController : UIViewController <CMHeadphoneMotionManagerDelegate>
@end

@interface MouseController ()
- (void)volumeSettled;
- (void)resetVolume;
- (void)scrollByVolume:(float)change;
- (void)rotationRulesChanged;
@end

@implementation MouseController {
    CMHeadphoneMotionManager *_motion;
    AVAudioEngine *_engine;
    AVAudioPlayerNode *_player;
    NSMutableArray *_targets;  // pairs of [command, token]
    NSDate *_lastPressDate;
    int _socket;
    BOOL _running, _paused;
    dispatch_source_t _reader;
    NSTimer *_pingTimer;
    NSMutableArray<NSDictionary *> *_computers;  // name, host, port
    NSInteger _current;
    struct sockaddr_in _address[16];
    NSTimeInterval _lastPong[16], _startedAt;
    UIStackView *_list;
    UIButton *_addButton;
    UIButton *_scrollButton, *_calibrateButton;
    UISlider *_sliders[6];  // see SliderNames
    UILabel *_sliderLabels[6];
    UISwitch *_flickSwitch, *_snapSwitch;
    CMDeviceMotionSensorLocation _sensor;
    BOOL _restart;
    UIButton *_updateButton;
    NSString *_newVersion;
    BOOL _refused[16];
    UISegmentedControl *_tabs;
    RemoteView *_remote;
    UIView *_homePage;
    CMMotionManager *_phone;
    BOOL _holdingToPoint, _pointStarted;
    double _pointYaw, _pointPitch, _pointRestX, _pointRestY;
    NSTimer *_volumePoll, *_glide;
    float _glideLeft;  // wheel travel still to be sent
    UIStackView *_controls;
    UISwitch *_autoSwitch;
    UIImpactFeedbackGenerator *_feedback;
    BOOL _scrolling, _calibrating;
    UIButton *_gestureButtons[5];
    UISwitch *_swipeSwitch, *_bufferSwitch, *_tapSwitch;
    UISlider *_tapSlider;
    UILabel *_tapLabel;
    MPVolumeView *_volumeView;
    float _volumeBefore, _lastVolume;
    BOOL _watchingVolume, _resettingVolume;
    NSTimeInterval _lastSwipe, _lastTapTime;
    int _taps;
    UIButton *_startButton, *_recenterButton, *_pauseButton, *_leftButton, *_rightButton;
    UILabel *_status, *_headphones, *_angles, *_lastClick;
}

#pragma mark - UI

- (UILabel *)label:(NSString *)text {
    UILabel *label = [UILabel new];
    label.text = text;
    label.numberOfLines = 0;
    return label;
}

- (UIButton *)button:(NSString *)title action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:title forState:UIControlStateNormal];
    button.titleLabel.font = [UIFont boldSystemFontOfSize:20];
    button.backgroundColor = [UIColor.systemBlueColor colorWithAlphaComponent:0.15];
    button.layer.cornerRadius = 12;
    [button.heightAnchor constraintGreaterThanOrEqualToConstant:56].active = YES;
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    _socket = -1;
    _motion = [CMHeadphoneMotionManager new];
    _motion.delegate = self;
    _targets = [NSMutableArray new];
    self.view.backgroundColor = UIColor.systemBackgroundColor;

    UILabel *title = [self label:@"AirPods Mouse"];
    title.font = [UIFont boldSystemFontOfSize:30];
    [self loadComputers];
    _list = [UIStackView new];
    _list.axis = UILayoutConstraintAxisVertical;
    _list.spacing = 8;
    UILabel *heading = [self label:@"Computers (tap to use, hold to edit)"];
    heading.textColor = UIColor.secondaryLabelColor;
    _addButton = [self button:@"Add computer" action:@selector(addComputer)];
    _startButton = [self button:@"Start" action:@selector(toggleRun)];
    _recenterButton = [self button:@"Recenter (F9)" action:@selector(recenter)];
    _scrollButton = [self button:@"Scroll mode (F4)" action:@selector(toggleScroll)];
    _calibrateButton = [self button:@"Calibrate (F3)" action:@selector(calibrate)];
    _feedback = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleHeavy];
    NSArray *ranges = @[ @[ @0.4, @3, @1 ], @[ @(log2(0.1)), @(log2(10)), @0 ], @[ @1, @20, @5 ],
                         @[ @0, @80, @30 ], @[ @8, @28, @14 ], @[ @15, @90, @40 ] ];
    _controls = [UIStackView new];
    _controls.axis = UILayoutConstraintAxisVertical;
    _controls.spacing = 6;
    _flickSwitch = [UISwitch new];
    _flickSwitch.on = YES;
    _snapSwitch = [UISwitch new];
    for (UISwitch *each in @[ _flickSwitch, _snapSwitch ])
        [each addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
    for (int i = 0; i < 6; i++) {
        if (i == 3) {
            [_controls addArrangedSubview:[self row:@"Head dip to a shoulder clicks" with:_flickSwitch]];
            [_controls addArrangedSubview:[self row:@"A near miss clicks the nearest button" with:_snapSwitch]];
        }
        _sliderLabels[i] = [self label:@""];
        _sliders[i] = [UISlider new];
        _sliders[i].minimumValue = [ranges[i][0] floatValue];
        _sliders[i].maximumValue = [ranges[i][1] floatValue];
        _sliders[i].value = [ranges[i][2] floatValue];
        _sliders[i].tag = i;
        [_sliders[i] addTarget:self action:@selector(sliderMoved:) forControlEvents:UIControlEventValueChanged];
        [_sliders[i] addTarget:self action:@selector(sliderReleased:)
              forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside];
        [_controls addArrangedSubview:_sliderLabels[i]];
        [_controls addArrangedSubview:_sliders[i]];
        [self sliderMoved:_sliders[i]];
    }
    _autoSwitch = [UISwitch new];
    _autoSwitch.on = [NSUserDefaults.standardUserDefaults boolForKey:@"autoSwitch"];
    [_autoSwitch addTarget:self action:@selector(autoChanged) forControlEvents:UIControlEventValueChanged];
    UIStackView *autoRow = [[UIStackView alloc] initWithArrangedSubviews:@[
        [self label:@"Switch computers automatically"], _autoSwitch
    ]];
    autoRow.alignment = UIStackViewAlignmentCenter;
    _pauseButton = [self button:@"Pause mouse" action:@selector(togglePause)];
    _leftButton = [self button:@"Left click" action:@selector(leftClick)];
    _rightButton = [self button:@"Right click" action:@selector(rightClick)];
    UIStackView *clicks = [[UIStackView alloc] initWithArrangedSubviews:@[ _leftButton, _rightButton ]];
    clicks.spacing = 12;
    clicks.distribution = UIStackViewDistributionFillEqually;
    _headphones = [self label:@"Waiting for AirPods…"];
    _status = [self label:@"Idle"];
    _angles = [self label:@"Yaw —   Pitch —   Roll —"];
    _lastClick = [self label:@"Last click: none yet"];
    UIStackView *options = [self buildOptions];
    _updateButton = [self button:@"Check for update" action:@selector(updateTapped)];
    [self checkForUpdate:NO];
    UIStackView *backup = [[UIStackView alloc] initWithArrangedSubviews:@[
        [self button:@"Copy backup" action:@selector(copyBackup)],
        [self button:@"Restore backup" action:@selector(restoreBackup)]
    ]];
    backup.spacing = 12;
    backup.distribution = UIStackViewDistributionFillEqually;
    UILabel *help = [self label:@"Turn your head to move the cursor.\n"
                                 "A quick dip toward a shoulder clicks that side.\n"
                                 "Press or swipe an AirPod stem for the actions above.\n"
                                 "iOS doesn't say which AirPod you touched.\n"
                                 "You can leave the app once it is streaming, but don't play music or video."];
    help.textColor = UIColor.secondaryLabelColor;
    help.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCallout];

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[
        title, heading, _list, _addButton, autoRow, _startButton, _recenterButton, _scrollButton, _calibrateButton,
        _pauseButton, clicks, _controls,
        _headphones, _status, _angles, _lastClick, options, backup, help, _updateButton
    ]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 12;
    stack.translatesAutoresizingMaskIntoConstraints = NO;

    UIScrollView *scroll = [UIScrollView new];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    [self.view addSubview:scroll];
    [scroll addSubview:stack];
    _homePage = scroll;
    [self buildTabs];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    UILayoutGuide *content = scroll.contentLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:_tabs.bottomAnchor constant:8],
        [scroll.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:content.topAnchor constant:16],
        [stack.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-16],
        [stack.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:20],
        [stack.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-20],
        [stack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-40],
    ]];
    [self refresh];
}

#pragma mark - Rotation

// Everything turns with the phone except the pointer, where aiming depends on
// how it is held, and the presenter.
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    Tab tab = _tabs.selectedSegmentIndex;
    if (tab == TabPointer || tab == TabPresent) return UIInterfaceOrientationMaskPortrait;
    return UIInterfaceOrientationMaskAllButUpsideDown;
}

- (void)rotationRulesChanged {
    SEL update = NSSelectorFromString(@"setNeedsUpdateOfSupportedInterfaceOrientations");  // iOS 16
    if ([self respondsToSelector:update])
        ((void (*)(id, SEL))[self methodForSelector:update])(self, update);
    else
        [UIViewController attemptRotationToDeviceOrientation];
}

#pragma mark - Tabs

- (void)buildTabs {
    _phone = [CMMotionManager new];
    _tabs = [[UISegmentedControl alloc] initWithItems:@[ @"Home", @"Trackpad", @"Pointer", @"Present", @"Keys" ]];
    _tabs.selectedSegmentIndex = TabHome;
    [_tabs addTarget:self action:@selector(tabChanged) forControlEvents:UIControlEventValueChanged];
    _remote = [RemoteView new];
    __weak MouseController *weakSelf = self;
    _remote.send = ^(NSDictionary *message) { [weakSelf send:message]; };
    _remote.pointing = ^(BOOL held) { [weakSelf point:held]; };
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    for (UIView *view in @[ _tabs, _remote ]) {
        view.translatesAutoresizingMaskIntoConstraints = NO;
        [self.view addSubview:view];
    }
    [NSLayoutConstraint activateConstraints:@[
        [_tabs.topAnchor constraintEqualToAnchor:safe.topAnchor constant:6],
        [_tabs.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:10],
        [_tabs.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-10],
        [_remote.topAnchor constraintEqualToAnchor:_tabs.bottomAnchor constant:8],
        [_remote.bottomAnchor constraintEqualToAnchor:self.view.keyboardLayoutGuide.topAnchor],
        [_remote.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [_remote.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
    ]];
    [_remote showTab:TabHome];
    _remote.hidden = YES;
}

- (void)tabChanged {
    Tab tab = _tabs.selectedSegmentIndex;
    _holdingToPoint = NO;
    [self rotationRulesChanged];
    _homePage.hidden = tab != TabHome;
    _remote.hidden = tab == TabHome;
    [_remote showTab:tab];
    if (tab != TabHome && !_running) [self start];
    if (tab == TabPointer) [self startPhoneMotion];
    if (tab != TabHome && !_running)
        [self tell:@"Not connected" message:@"Add your computer on the Home tab, then tap Start."];
    [self resetVolume];
}

// Left running once started, so the phone's sense of "straight ahead" stays put.
- (void)startPhoneMotion {
    if (!_running || _phone.isDeviceMotionActive || !_phone.isDeviceMotionAvailable) return;
    _phone.deviceMotionUpdateInterval = 1.0 / 50;
    __weak MouseController *weakSelf = self;
    [_phone startDeviceMotionUpdatesToQueue:NSOperationQueue.mainQueue
                                withHandler:^(CMDeviceMotion *data, NSError *error) {
                                    [weakSelf phoneMoved:data];
                                }];
}

- (void)phoneMoved:(CMDeviceMotion *)data {
    Tab tab = _tabs.selectedSegmentIndex;
    if (!data) return;
    CMAttitude *a = data.attitude;
    if (tab == TabPresent && _holdingToPoint) [self pointBy:a];
    if (tab != TabPointer) return;
    [self send:@{@"t" : @(data.timestamp), @"yaw" : @(a.yaw), @"pitch" : @(a.pitch), @"roll" : @(a.roll),
                 @"src" : @"phone"}];
}

// While presenting, the cursor carries on from where it is: no calibration, so
// it works from anywhere in the room.
- (void)pointBy:(CMAttitude *)a {
    if (_pointStarted) {
        double turn = remainder(a.yaw - _pointYaw, 2 * M_PI), tip = a.pitch - _pointPitch;
        _pointRestX -= turn * 180 / M_PI * 35;  // pixels per degree
        _pointRestY -= tip * 180 / M_PI * 35;
        int dx = (int)_pointRestX, dy = (int)_pointRestY;
        _pointRestX -= dx;
        _pointRestY -= dy;
        if (dx || dy) [self send:@{@"move" : @[ @(dx), @(dy) ]}];
    }
    _pointStarted = YES;
    _pointYaw = a.yaw;
    _pointPitch = a.pitch;
}

- (void)point:(BOOL)held {
    _holdingToPoint = held;
    _pointStarted = NO;
    if (held) [self startPhoneMotion];
}

#pragma mark - Backup

// Deleting the app erases its settings, and iOS gives nothing that reliably
// survives that inside LiveContainer, so they can be carried on the clipboard.
static NSArray<NSString *> *BackupKeys(void) {
    return [@[ @"computers", @"current", @"autoSwitch", @"swipe", @"swipeBuffer", @"tap", @"tapStrength", @"padSpeed", @"volumeScrolls",
               @"pairKey" ] arrayByAddingObjectsFromArray:GestureKeys()];
}

- (void)copyBackup {
    NSMutableDictionary *saved = [NSMutableDictionary new];
    for (NSString *key in BackupKeys()) saved[key] = [NSUserDefaults.standardUserDefaults objectForKey:key];
    NSData *data = [NSJSONSerialization dataWithJSONObject:saved options:0 error:nil];
    if (!data) return;
    UIPasteboard.generalPasteboard.string = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    [self tell:@"Backup copied" message:@"Paste it into Notes now and keep it private. After a reinstall, "
                                        "copy it from Notes and tap Restore backup."];
}

- (void)restoreBackup {
    NSData *data = [UIPasteboard.generalPasteboard.string dataUsingEncoding:NSUTF8StringEncoding];
    id saved = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (![saved isKindOfClass:NSDictionary.class] || ![saved[@"computers"] isKindOfClass:NSArray.class]
        || [saved[@"computers"] count] > 16) {
        [self tell:@"No backup found" message:@"Copy your saved backup text first, then tap Restore backup."];
        return;
    }
    for (id c in saved[@"computers"])
        for (NSString *field in @[ @"name", @"host", @"port" ])
            if (![c isKindOfClass:NSDictionary.class] || ![c[field] isKindOfClass:NSString.class]) {
                [self tell:@"Backup is damaged" message:@"A computer entry is incomplete."];
                return;
            }
    if (_running) [self stop];
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    for (NSString *key in BackupKeys())
        if (saved[key]) [d setObject:saved[key] forKey:key];
    [self loadComputers];
    [self showActions];
    _autoSwitch.on = [d boolForKey:@"autoSwitch"];
    _swipeSwitch.on = [d objectForKey:@"swipe"] ? [d boolForKey:@"swipe"] : YES;
    _bufferSwitch.on = [d boolForKey:@"swipeBuffer"];
    _tapSwitch.on = [d boolForKey:@"tap"];
    if ([d floatForKey:@"tapStrength"] > 0) _tapSlider.value = [d floatForKey:@"tapStrength"];
    [self optionsChanged];
    [self showComputers];
    [self tell:@"Restored" message:@"Your computers and choices are back. Tap Start."];
}

#pragma mark - Updates

static NSString *const kSource = @"https://raw.githubusercontent.com/nagarajan1295/airpods-mouse/main/apps.json";
static NSString *const kDownload =
    @"https://github.com/nagarajan1295/airpods-mouse/releases/latest/download/AirPodsMouse.ipa";

- (NSString *)version {
    return NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"0";
}

// Reads the same source file LiveContainer does and compares version numbers.
- (void)checkForUpdate:(BOOL)aloud {
    NSURLRequest *request = [NSURLRequest requestWithURL:[NSURL URLWithString:kSource]
                                             cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                         timeoutInterval:15];
    __weak MouseController *weakSelf = self;
    [[NSURLSession.sharedSession dataTaskWithRequest:request
                                   completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        id json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        id latest = nil;
        if ([json isKindOfClass:NSDictionary.class])
            latest = [[[json[@"apps"] firstObject][@"versions"] firstObject] objectForKey:@"version"];
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf found:latest aloud:aloud]; });
    }] resume];
}

- (void)found:(NSString *)latest aloud:(BOOL)aloud {
    if (![latest isKindOfClass:NSString.class]) {
        if (aloud) [self tell:@"Couldn't check" message:@"No answer from GitHub. Try again with internet access."];
        return;
    }
    BOOL newer = [latest compare:[self version] options:NSNumericSearch] == NSOrderedDescending;
    _newVersion = newer ? latest : nil;
    [_updateButton setTitle:newer ? [NSString stringWithFormat:@"Update to %@ available", latest]
                                  : [NSString stringWithFormat:@"Version %@ is up to date", [self version]]
                   forState:UIControlStateNormal];
    if (newer && aloud) [self offerUpdate];
}

- (void)updateTapped {
    if (_newVersion) [self offerUpdate];
    else [self checkForUpdate:YES];
}

// LiveContainer won't install while an app is running inside it, so hand over.
- (void)offerUpdate {
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:[NSString stringWithFormat:@"Version %@ is available", _newVersion]
                         message:@"Close this app and reopen LiveContainer. Then either tap Install in Sources, "
                                  "or use Install from URL with the copied link."
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Copy link" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        UIPasteboard.generalPasteboard.string = kDownload;
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Later" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)tell:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark - Gesture options

- (UIStackView *)row:(NSString *)title with:(UIView *)control {
    [control setContentCompressionResistancePriority:UILayoutPriorityRequired
                                             forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[ [self label:title], control ]];
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 8;
    return row;
}

- (UISwitch *)toggle:(NSString *)key fallback:(BOOL)fallback {
    UISwitch *toggle = [UISwitch new];
    NSNumber *saved = [NSUserDefaults.standardUserDefaults objectForKey:key];
    toggle.on = saved ? saved.boolValue : fallback;
    [toggle addTarget:self action:@selector(optionsChanged) forControlEvents:UIControlEventValueChanged];
    return toggle;
}

- (NSString *)actionFor:(NSUInteger)gesture {
    NSString *saved = [NSUserDefaults.standardUserDefaults stringForKey:GestureKeys()[gesture]];
    return [ActionIds() containsObject:saved] ? saved : GestureDefaults()[gesture];
}

- (UIStackView *)buildOptions {
    UIStackView *options = [UIStackView new];
    options.axis = UILayoutConstraintAxisVertical;
    options.spacing = 10;
    UILabel *heading = [self label:@"Presses and taps (tap a row to change it)"];
    heading.textColor = UIColor.secondaryLabelColor;
    [options addArrangedSubview:heading];
    for (int i = 0; i < 5; i++) {
        _gestureButtons[i] = [self button:@"" action:@selector(chooseAction:)];
        _gestureButtons[i].tag = i;
        _gestureButtons[i].titleLabel.font = [UIFont systemFontOfSize:17];
        [options addArrangedSubview:_gestureButtons[i]];
    }
    [self showActions];
    _swipeSwitch = [self toggle:@"swipe" fallback:YES];
    _bufferSwitch = [self toggle:@"swipeBuffer" fallback:NO];
    _tapSwitch = [self toggle:@"tap" fallback:NO];
    [options addArrangedSubview:[self row:@"Swipe changes speed (also the volume buttons)" with:_swipeSwitch]];
    [options addArrangedSubview:[self row:@"In scroll mode, swipe changes the buffer instead" with:_bufferSwitch]];
    [options addArrangedSubview:[self row:@"Double/triple tap an AirPod (experimental)" with:_tapSwitch]];
    _tapSlider = [UISlider new];
    _tapSlider.minimumValue = 0.1;
    _tapSlider.maximumValue = 1.5;
    float saved = [NSUserDefaults.standardUserDefaults floatForKey:@"tapStrength"];
    _tapSlider.value = saved > 0 ? saved : 0.4;
    [_tapSlider addTarget:self action:@selector(optionsChanged) forControlEvents:UIControlEventValueChanged];
    _tapLabel = [self label:@""];
    [options addArrangedSubview:_tapLabel];
    [options addArrangedSubview:_tapSlider];
    [self optionsChanged];
    return options;
}

- (void)showActions {
    for (int i = 0; i < 5; i++) {
        NSString *name = ActionNames()[[ActionIds() indexOfObject:[self actionFor:i]]];
        [_gestureButtons[i] setTitle:[NSString stringWithFormat:@"%@:  %@", GestureNames()[i], name]
                            forState:UIControlStateNormal];
    }
}

- (void)chooseAction:(UIButton *)row {
    NSUInteger gesture = row.tag;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:GestureNames()[gesture] message:nil
                                                            preferredStyle:UIAlertControllerStyleAlert];
    __weak MouseController *weakSelf = self;
    for (NSUInteger i = 0; i < ActionIds().count; i++)
        [alert addAction:[UIAlertAction actionWithTitle:ActionNames()[i] style:UIAlertActionStyleDefault
                                                handler:^(UIAlertAction *a) {
            [NSUserDefaults.standardUserDefaults setObject:ActionIds()[i] forKey:GestureKeys()[gesture]];
            [weakSelf showActions];
        }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)optionsChanged {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    [d setBool:_swipeSwitch.on forKey:@"swipe"];
    [d setBool:_bufferSwitch.on forKey:@"swipeBuffer"];
    [d setBool:_tapSwitch.on forKey:@"tap"];
    [d setFloat:_tapSlider.value forKey:@"tapStrength"];
    _tapLabel.text = [NSString stringWithFormat:@"Tap strength needed: %.2f g (lower = more sensitive)", _tapSlider.value];
}

- (void)perform:(NSUInteger)gesture {
    NSString *action = [self actionFor:gesture];
    if ([action isEqualToString:@"toggle_scroll"]) [self toggleScroll];
    else if ([action isEqualToString:@"recenter"]) [self recenter];
    else if ([action isEqualToString:@"pause"]) [self togglePause];
    else {
        if (![action isEqualToString:@"none"]) [self click:action];
        return;  // clicks vibrate when the PC confirms them
    }
    [_feedback impactOccurred];
}

#pragma mark - Taps (read from the motion sensor)

// A tap on the AirPod is a sharp jolt while the head is hardly turning. Two or
// three of them close together count; a single one is too easy to set off.
- (void)detectTap:(CMDeviceMotion *)data {
    if (!_tapSwitch.on) { _taps = 0; return; }
    CMAcceleration a = data.userAcceleration;
    CMRotationRate r = data.rotationRate;
    double jolt = sqrt(a.x * a.x + a.y * a.y + a.z * a.z);
    double turning = sqrt(r.x * r.x + r.y * r.y + r.z * r.z);
    NSTimeInterval now = data.timestamp;
    if (jolt >= _tapSlider.value && turning < 1.5) {
        if (now - _lastTapTime > 0.12) {  // one tap can span two readings
            if (now - _lastTapTime > 0.45) _taps = 0;
            _taps++;
            _lastTapTime = now;
            _lastClick.text = [NSString stringWithFormat:@"Tap %d felt (%.2f g)", _taps, jolt];
        }
    } else if (_taps && now - _lastTapTime > 0.45) {
        if (_taps == 2) [self perform:3];
        else if (_taps == 3) [self perform:4];
        _taps = 0;
    }
}

#pragma mark - Swipes (they arrive as volume changes)

- (void)startWatchingVolume {
    AVAudioSession *session = AVAudioSession.sharedInstance;
    _volumeBefore = session.outputVolume;
    if (!_volumeView) {
        _volumeView = [[MPVolumeView alloc] initWithFrame:CGRectMake(-2000, -2000, 100, 40)];
        [self.view addSubview:_volumeView];
    }
    [session addObserver:self forKeyPath:@"outputVolume" options:0 context:NULL];
    _watchingVolume = YES;
    _lastVolume = _volumeBefore;
    // Key-value observing alone can miss changes, so also listen and poll.
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(volumeNoticed)
                                               name:@"SystemVolumeDidChange" object:nil];
    [UIApplication.sharedApplication beginReceivingRemoteControlEvents];
    _volumePoll = [NSTimer scheduledTimerWithTimeInterval:0.03 target:self selector:@selector(volumeChanged)
                                                 userInfo:nil repeats:YES];
    [self resetVolume];
}

// Back to the middle, so there is always room to swipe in both directions.
- (void)setVolume:(float)volume {
    NSMutableArray<UIView *> *views = [_volumeView.subviews mutableCopy];
    for (NSUInteger i = 0; i < views.count; i++) [views addObjectsFromArray:views[i].subviews];
    for (UIView *view in views)
        if ([view isKindOfClass:UISlider.class]) {
            [(UISlider *)view setValue:volume animated:NO];
            [(UISlider *)view sendActionsForControlEvents:UIControlEventTouchUpInside];
        }
}

- (void)resetVolume {
    if (!_watchingVolume || !(_swipeSwitch.on || _scrolling || _tabs.selectedSegmentIndex != TabHome)) return;
    _resettingVolume = fabsf(_lastVolume - 0.5f) > 0.01f;
    [self setVolume:0.5f];
    __weak MouseController *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC * 3 / 10), dispatch_get_main_queue(), ^{
        [weakSelf volumeSettled];
    });
}

// If iOS didn't move the volume back, don't swallow the next press, and say if
// it is stuck at an end where one button can't change anything.
- (void)volumeSettled {
    if (!_watchingVolume) return;
    _resettingVolume = NO;
    float volume = AVAudioSession.sharedInstance.outputVolume;
    if (volume > 0.97f || volume < 0.03f) {
        NSString *note = volume > 0.5f ? @"Volume is at maximum: press down once" : @"Volume is at zero: press up once";
        _lastClick.text = note;
        [_remote showNote:note];
    }
}

- (void)stopWatchingVolume {
    if (!_watchingVolume) return;
    [AVAudioSession.sharedInstance removeObserver:self forKeyPath:@"outputVolume"];
    _watchingVolume = NO;
    [_volumePoll invalidate];
    _volumePoll = nil;
    [_glide invalidate];
    _glide = nil;
    _glideLeft = 0;
    [NSNotificationCenter.defaultCenter removeObserver:self name:@"SystemVolumeDidChange" object:nil];
    [self setVolume:_volumeBefore];
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    dispatch_async(dispatch_get_main_queue(), ^{ [self volumeChanged]; });
}

- (void)volumeNoticed {
    dispatch_async(dispatch_get_main_queue(), ^{ [self volumeChanged]; });
}

// One volume button press (1/16) is three wheel notches.
- (void)scrollByVolume:(float)change {
    float amount = MAX(-960, MIN(960, change * 5760));
    if (amount * _glideLeft < 0) _glideLeft = 0;  // turned back: drop what was left
    _glideLeft += amount;
    if (!_glide)
        _glide = [NSTimer scheduledTimerWithTimeInterval:1.0 / 60 target:self selector:@selector(glide)
                                                userInfo:nil repeats:YES];
    NSString *note = change > 0 ? @"Crown / volume: scroll up" : @"Crown / volume: scroll down";
    _lastClick.text = note;
    [_remote showNote:note];
    // Recentring while the crown is still turning would fight it, so wait for a
    // pause unless it is close to running out of room.
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(resetVolume) object:nil];
    float volume = _lastVolume;
    if (volume > 0.92f || volume < 0.08f) [self resetVolume];
    else [self performSelector:@selector(resetVolume) withObject:nil afterDelay:2.5];
}

// Each crown step arrives as a jump; send it as many small wheel movements.
- (void)glide {
    int step = (int)lroundf(_glideLeft * 0.18f);
    if (!step) step = _glideLeft > 0 ? 4 : -4;
    if (fabsf(_glideLeft) <= 4) {
        step = (int)lroundf(_glideLeft);
        [_glide invalidate];
        _glide = nil;
    }
    _glideLeft -= step;
    if (step) [self send:@{@"scroll" : @(step)}];
}

- (void)volumeChanged {
    if (!_watchingVolume) return;
    float volume = AVAudioSession.sharedInstance.outputVolume;
    float change = volume - _lastVolume;
    _lastVolume = volume;
    if (_resettingVolume && fabsf(volume - 0.5f) < 0.03f) { _resettingVolume = NO; return; }
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    Tab tab = _tabs.selectedSegmentIndex;
    // In scroll mode the watch's Digital Crown (or the volume buttons) scrolls. The
    // crown moves the volume in small steps, so scroll by how far it went.
    if (_scrolling && tab != TabPresent) {
        if (fabsf(change) >= 0.004f) [self scrollByVolume:change];
        return;
    }
    if ((tab == TabHome && !_swipeSwitch.on) || fabsf(change) < 0.01f || now - _lastSwipe < 0.15) return;
    _lastSwipe = now;
    BOOL buffer = _scrolling && _bufferSwitch.on;
    NSString *command = change > 0 ? (buffer ? @"wider" : @"faster") : (buffer ? @"narrower" : @"slower");
    BOOL up = change > 0;
    NSString *did;
    if (tab == TabPresent) {
        [self send:@{@"key" : up ? @"right" : @"left"}];
        did = up ? @"next slide" : @"previous slide";
    } else if (tab == TabPointer && [NSUserDefaults.standardUserDefaults boolForKey:@"volumeScrolls"]) {
        [self send:@{@"scroll" : @(up ? 360 : -360)}];
        did = up ? @"scroll up" : @"scroll down";
    } else if (tab == TabPointer) {
        [self send:@{@"cmd" : up ? @"left_click" : @"right_click"}];
        did = up ? @"left click" : @"right click";
    } else if (tab != TabHome) {
        [self send:@{@"scroll" : @(up ? 360 : -360)}];
        did = up ? @"scroll up" : @"scroll down";
    } else {
        [self send:@{@"cmd" : command}];
        [self pingSoon];
        did = command;
    }
    NSString *note = [NSString stringWithFormat:@"Volume %@: %@", up ? @"up" : @"down", did];
    _lastClick.text = note;
    [_remote showNote:note];
    __weak MouseController *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC * 2 / 5), dispatch_get_main_queue(), ^{
        [weakSelf resetVolume];
    });
}

- (void)refresh {
    [_startButton setTitle:_running ? @"Stop" : @"Start" forState:UIControlStateNormal];
    [_pauseButton setTitle:_paused ? @"Resume mouse" : @"Pause mouse" forState:UIControlStateNormal];
    for (UIView *view in @[ _recenterButton, _scrollButton, _calibrateButton, _pauseButton, _leftButton, _rightButton,
                            _controls ])
        view.hidden = !_running;
    [_scrollButton setTitle:_scrolling ? @"Scroll mode: ON (F4)" : @"Scroll mode (F4)" forState:UIControlStateNormal];
    [_calibrateButton setTitle:_calibrating ? @"Capture this spot (F3)" : @"Calibrate (F3)" forState:UIControlStateNormal];
    [self showComputers];
}

#pragma mark - Computers

- (void)loadComputers {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    _computers = [[d arrayForKey:@"computers"] mutableCopy] ?: [NSMutableArray new];
    NSString *old = [d stringForKey:@"pcHost"];  // the single address of the first version
    if (_computers.count == 0 && old.length)
        [_computers addObject:@{@"name" : @"My PC", @"host" : old, @"port" : [d stringForKey:@"pcPort"] ?: @"5005"}];
    _current = MIN(MAX([d integerForKey:@"current"], 0), MAX((NSInteger)_computers.count - 1, 0));
}

- (void)saveComputers {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    [d setObject:_computers forKey:@"computers"];
    [d setInteger:_current forKey:@"current"];
    [d removeObjectForKey:@"pcHost"];
}

- (BOOL)isReachable:(NSInteger)i {
    return _running && _lastPong[i] > 0 && NSProcessInfo.processInfo.systemUptime - _lastPong[i] < 6;
}

- (void)showComputers {
    // rows are reused, so a tap isn't lost when the list refreshes
    while (_list.arrangedSubviews.count > _computers.count) [_list.arrangedSubviews.lastObject removeFromSuperview];
    while (_list.arrangedSubviews.count < _computers.count) {
        UIButton *row = [self button:@"" action:@selector(pickComputer:)];
        row.tag = _list.arrangedSubviews.count;
        [row addGestureRecognizer:[[UILongPressGestureRecognizer alloc] initWithTarget:self
                                                                                action:@selector(holdComputer:)]];
        [_list addArrangedSubview:row];
    }
    for (NSInteger i = 0; i < (NSInteger)_computers.count; i++) {
        NSDictionary *c = _computers[i];
        UIButton *row = (UIButton *)_list.arrangedSubviews[i];
        [row setTitle:[NSString stringWithFormat:@"%@%@  (%@)%@", i == _current ? @"✓ " : @"", c[@"name"], c[@"host"],
                                                 [self isReachable:i] ? @"  ●" : @""]
             forState:UIControlStateNormal];
        row.backgroundColor = [UIColor.systemGreenColor colorWithAlphaComponent:i == _current ? 0.3 : 0.08];
    }
}

#pragma mark - Buttons and sliders

- (void)toggleScroll { [self send:@{@"cmd" : @"toggle_scroll"}]; [self pingSoon]; }
- (void)calibrate { [self send:@{@"cmd" : @"calibrate"}]; [self pingSoon]; }

- (void)pingSoon {
    __weak MouseController *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 4), dispatch_get_main_queue(), ^{ [weakSelf ping]; });
}

- (void)sliderMoved:(UISlider *)slider {
    float v = slider.value;
    NSString *text = @[
        [NSString stringWithFormat:@"Cursor speed %.2fx", v],
        [NSString stringWithFormat:@"Scroll speed %.2fx", pow(2, v)],
        [NSString stringWithFormat:@"Scroll buffer %.0f°", v],
        v < 1 ? @"Click assist: off" : [NSString stringWithFormat:@"Click assist: holds within %.0f pixels", v],
        [NSString stringWithFormat:@"Head dip: %.0f° far (lower = easier)", v],
        [NSString stringWithFormat:@"Head dip: %.0f°/s quick (lower = easier)", v],
    ][slider.tag];
    _sliderLabels[slider.tag].text = text;
}

- (void)sliderReleased:(UISlider *)slider {
    double v = slider.value;
    double value = slider.tag == 1 ? pow(2, v) : slider.tag == 0 ? v : round(v);
    [self send:@{@"set" : SliderNames()[slider.tag], @"value" : @(value)}];
}

- (void)switchChanged:(UISwitch *)toggle {
    [self send:@{@"set" : toggle == _flickSwitch ? @"flick" : @"snap", @"value" : @(toggle.on ? 1 : 0)}];
}

- (void)autoChanged {
    [NSUserDefaults.standardUserDefaults setBool:_autoSwitch.on forKey:@"autoSwitch"];
}

// The selected computer's own settings, so the sliders show what it is using.
- (void)showStatus:(NSDictionary *)reply {
    if (reply[@"flick"]) [_flickSwitch setOn:[reply[@"flick"] boolValue] animated:NO];
    if (reply[@"snap"]) [_snapSwitch setOn:[reply[@"snap"] boolValue] animated:NO];
    for (int i = 0; i < 6; i++) {
        NSNumber *n = reply[SliderNames()[i]];
        if (![n isKindOfClass:NSNumber.class] || _sliders[i].isTracking) continue;
        _sliders[i].value = i == 1 ? log2(n.doubleValue) : n.doubleValue;
        [self sliderMoved:_sliders[i]];
    }
    BOOL wasScrolling = _scrolling;
    _scrolling = [reply[@"scrolling"] boolValue];
    if (_scrolling && !wasScrolling) [self resetVolume];  // room to turn both ways
    _paused = [reply[@"paused"] boolValue];
    _calibrating = [reply[@"calibrating"] boolValue];
    [self refresh];
}

- (void)pickComputer:(UIButton *)row {
    [self useComputer:row.tag];
}

- (void)useComputer:(NSInteger)i {
    _current = i;
    _startedAt = NSProcessInfo.processInfo.systemUptime;  // give it a moment to answer
    [self saveComputers];
    if (_running) _status.text = [@"Streaming to " stringByAppendingString:_computers[i][@"name"]];
    [self showComputers];
}

- (void)addComputer {
    if (_computers.count >= 16) return;
    [self editAndResume:-1];
}

- (void)holdComputer:(UILongPressGestureRecognizer *)press {
    if (press.state == UIGestureRecognizerStateBegan) [self editAndResume:press.view.tag];
}

// Addresses are looked up at Start, so editing stops the stream until you finish.
- (void)editAndResume:(NSInteger)i {
    _restart = _running;
    if (_running) [self stop];
    [self edit:i];
}

- (void)resume {
    if (_restart) [self start];
    _restart = NO;
}

- (void)edit:(NSInteger)i {
    NSDictionary *c = i >= 0 ? _computers[i] : @{@"name" : @"", @"host" : @"", @"port" : @"5005"};
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:i >= 0 ? @"Edit computer" : @"Add computer"
                                                                   message:nil
                                                            preferredStyle:UIAlertControllerStyleAlert];
    NSArray *keys = @[ @"name", @"host", @"port" ];
    NSArray *hints = @[ @"Name (e.g. Lab PC)", @"IP address", @"Port" ];
    for (NSUInteger k = 0; k < keys.count; k++)
        [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
            field.placeholder = hints[k];
            field.text = c[keys[k]];
            field.autocorrectionType = UITextAutocorrectionTypeNo;
            if (k) field.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
        }];
    __weak MouseController *weakSelf = self;
    __weak UIAlertController *weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [weakSelf save:weakAlert.textFields at:i];
        [weakSelf resume];
    }]];
    if (i >= 0)
        [alert addAction:[UIAlertAction actionWithTitle:@"Delete" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
            [weakSelf remove:i];
            [weakSelf resume];
        }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:^(UIAlertAction *a) {
        [weakSelf resume];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)save:(NSArray<UITextField *> *)fields at:(NSInteger)i {
    NSCharacterSet *space = NSCharacterSet.whitespaceCharacterSet;
    NSString *name = [fields[0].text stringByTrimmingCharactersInSet:space];
    NSString *host = [fields[1].text stringByTrimmingCharactersInSet:space];
    int port = fields[2].text.intValue;
    if (!host.length || port < 1 || port > 65535) {
        _status.text = @"A computer needs an IP address and a port such as 5005";
        return;
    }
    NSDictionary *c = @{@"name" : name.length ? name : host, @"host" : host, @"port" : @(port).stringValue};
    if (i >= 0) _computers[i] = c;
    else {
        [_computers addObject:c];
        _current = _computers.count - 1;
    }
    [self saveComputers];
    [self showComputers];
}

- (void)remove:(NSInteger)i {
    [_computers removeObjectAtIndex:i];
    if (_current >= i && _current > 0) _current--;
    [self saveComputers];
    [self showComputers];
}

// Every two seconds ask each saved computer whether it is there, and move to
// one that answers if the selected one stops answering.
- (void)ping {
    if (_socket < 0) return;
    NSString *key = [NSUserDefaults.standardUserDefaults stringForKey:@"pairKey"];
    if (!key) {
        key = NSUUID.UUID.UUIDString;
        [NSUserDefaults.standardUserDefaults setObject:key forKey:@"pairKey"];
    }
    // the PC matches the start of this text, so keep "cmd" first
    NSData *message = [[NSString stringWithFormat:@"{\"cmd\":\"ping\",\"key\":\"%@\"}", key]
        dataUsingEncoding:NSUTF8StringEncoding];
    for (NSInteger i = 0; i < (NSInteger)_computers.count; i++)
        if (_address[i].sin_family)
            sendto(_socket, message.bytes, message.length, 0, (struct sockaddr *)&_address[i], sizeof(_address[i]));
    if (_autoSwitch.on && ![self isReachable:_current] && NSProcessInfo.processInfo.systemUptime - _startedAt > 6)
        for (NSInteger i = 0; i < (NSInteger)_computers.count; i++)
            if ([self isReachable:i]) {
                [self useComputer:i];
                break;
            }
    if (_refused[_current])
        _status.text = [_computers[_current][@"name"]
            stringByAppendingString:@" is paired with an older install. On that PC, right-click the tray icon "
                                     "and choose Forget paired phone."];
    else if (![self isReachable:_current] && NSProcessInfo.processInfo.systemUptime - _startedAt > 6)
        _status.text = [_computers[_current][@"name"] stringByAppendingString:@" isn't answering"];
    else
        _status.text = [@"Streaming to " stringByAppendingString:_computers[_current][@"name"]];
    [self showComputers];
}

- (void)readReplies {
    char buffer[1024];
    struct sockaddr_in from;
    socklen_t length = sizeof(from);
    ssize_t size = recvfrom(_socket, buffer, sizeof(buffer), 0, (struct sockaddr *)&from, &length);
    if (size <= 0) return;
    id reply = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:buffer length:size] options:0 error:nil];
    if (![reply isKindOfClass:NSDictionary.class]) return;
    for (NSInteger i = 0; i < (NSInteger)_computers.count; i++)
        if (_address[i].sin_addr.s_addr == from.sin_addr.s_addr && _address[i].sin_port == from.sin_port)
            if (reply[@"clicked"]) {
                [_feedback impactOccurred];  // iOS only vibrates while the app is on screen
                _lastClick.text = [@"Last click: " stringByAppendingString:[reply[@"clicked"] description]];
            } else if (reply[@"refused"]) {
                _refused[i] = YES;
            } else {
                _refused[i] = NO;
                _lastPong[i] = NSProcessInfo.processInfo.systemUptime;
                if (i == _current) [self showStatus:reply];
            }
}

#pragma mark - Controls

- (void)toggleRun {
    if (_running) [self stop];
    else [self start];
}

- (void)start {
    if (!_computers.count) { _status.text = @"Add a computer first"; return; }
    _socket = socket(AF_INET, SOCK_DGRAM, 0);
    if (_socket < 0) { _status.text = @"Network error"; return; }

    memset(_address, 0, sizeof(_address));
    memset(_lastPong, 0, sizeof(_lastPong));
    memset(_refused, 0, sizeof(_refused));
    for (NSInteger i = 0; i < (NSInteger)_computers.count; i++) {
        struct addrinfo hints = {0}, *result = NULL;
        hints.ai_family = AF_INET;
        hints.ai_socktype = SOCK_DGRAM;
        if (getaddrinfo([_computers[i][@"host"] UTF8String], [_computers[i][@"port"] UTF8String], &hints, &result) == 0 && result) {
            memcpy(&_address[i], result->ai_addr, sizeof(_address[i]));
            freeaddrinfo(result);
        }
    }

    int fd = _socket;
    _reader = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, fd, 0, dispatch_get_main_queue());
    __weak MouseController *weakSelf = self;
    dispatch_source_set_event_handler(_reader, ^{ [weakSelf readReplies]; });
    dispatch_source_set_cancel_handler(_reader, ^{ close(fd); });
    dispatch_resume(_reader);

    _running = YES;
    _paused = NO;
    _startedAt = NSProcessInfo.processInfo.systemUptime - 4;  // switch soon if it is silent
    _pingTimer = [NSTimer scheduledTimerWithTimeInterval:2 target:self selector:@selector(ping) userInfo:nil repeats:YES];
    if (_motion.isDeviceMotionAvailable) [self startMotion];
    else _headphones.text = @"AirPods head tracking isn't available; the other tabs still work";
    UIApplication.sharedApplication.idleTimerDisabled = YES;  // keep the screen awake
    _status.text = [@"Streaming to " stringByAppendingString:_computers[_current][@"name"]];
    NSError *error = nil;
    if (![self startButtons:&error])
        _status.text = [_status.text stringByAppendingFormat:@" (AirPods presses unavailable: %@)", error.localizedDescription];
    [self ping];
    [self refresh];
}

- (void)stop {
    [self stopButtons];
    [_motion stopDeviceMotionUpdates];
    [_phone stopDeviceMotionUpdates];
    [self closeSocket];
    _running = NO;
    UIApplication.sharedApplication.idleTimerDisabled = NO;
    _status.text = @"Stopped";
    [self refresh];
}

- (void)closeSocket {
    [_pingTimer invalidate];
    _pingTimer = nil;
    if (_reader) dispatch_source_cancel(_reader);  // closes the socket
    _reader = nil;
    _socket = -1;
}

- (void)recenter { [self send:@{@"cmd" : @"recenter"}]; }

- (void)togglePause {
    _paused = !_paused;
    [self send:@{@"cmd" : _paused ? @"pause" : @"resume"}];
    [self refresh];
}

- (void)leftClick { [self click:@"left_click"]; }
- (void)rightClick { [self click:@"right_click"]; }

- (void)click:(NSString *)name {
    [self send:@{@"cmd" : name}];
    NSDictionary *labels = @{@"left_click" : @"Left click", @"right_click" : @"Right click",
                             @"double_click" : @"Double-click"};
    _lastClick.text = [@"Last click: " stringByAppendingString:labels[name] ?: name];
}

- (void)send:(NSDictionary *)payload {
    if (_socket < 0) return;
    NSData *data = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
    if (data && _address[_current].sin_family)
        sendto(_socket, data.bytes, data.length, 0, (struct sockaddr *)&_address[_current], sizeof(_address[_current]));
}

#pragma mark - Motion

- (void)startMotion {
    __weak MouseController *weakSelf = self;
    [_motion startDeviceMotionUpdatesToQueue:NSOperationQueue.mainQueue
                                 withHandler:^(CMDeviceMotion *data, NSError *error) {
                                     [weakSelf handle:data error:error];
                                 }];
}

- (void)handle:(CMDeviceMotion *)data error:(NSError *)error {
    if (error) { _status.text = [@"Motion error: " stringByAppendingString:error.localizedDescription]; return; }
    if (!data) return;
    CMAttitude *a = data.attitude;
    if (_tabs.selectedSegmentIndex == TabHome)
        [self send:@{@"t" : @(data.timestamp), @"yaw" : @(a.yaw), @"pitch" : @(a.pitch), @"roll" : @(a.roll)}];
    double deg = 180.0 / M_PI;
    _angles.text = [NSString stringWithFormat:@"Yaw %.1f°   Pitch %.1f°   Roll %.1f°",
                                              a.yaw * deg, a.pitch * deg, a.roll * deg];
    [self detectTap:data];
    if (data.sensorLocation != _sensor) {
        _sensor = data.sensorLocation;
        _headphones.text = _sensor == CMDeviceMotionSensorLocationHeadphoneLeft
            ? @"Motion and taps come from your LEFT AirPod"
            : _sensor == CMDeviceMotionSensorLocationHeadphoneRight
                ? @"Motion and taps come from your RIGHT AirPod"
                : @"AirPods head tracking connected";
    }
}

- (void)headphoneMotionManagerDidConnect:(CMHeadphoneMotionManager *)manager {
    dispatch_async(dispatch_get_main_queue(), ^{ self->_headphones.text = @"AirPods head tracking connected"; });
}

- (void)headphoneMotionManagerDidDisconnect:(CMHeadphoneMotionManager *)manager {
    dispatch_async(dispatch_get_main_queue(), ^{ self->_sensor = CMDeviceMotionSensorLocationDefault; self->_headphones.text = @"Waiting for AirPods…"; });
}

#pragma mark - AirPods stem presses

// iOS only delivers AirPods button presses to the app that is playing audio,
// so while running this plays silence.
- (BOOL)startButtons:(NSError **)error {
    AVAudioSession *session = AVAudioSession.sharedInstance;
    if (![session setCategory:AVAudioSessionCategoryPlayback error:error]) return NO;
    if (![session setActive:YES error:error]) return NO;

    AVAudioFormat *format = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:44100 channels:2];
    AVAudioPCMBuffer *buffer = [[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:44100];
    buffer.frameLength = buffer.frameCapacity;
    for (int channel = 0; channel < 2; channel++)
        memset(buffer.floatChannelData[channel], 0, buffer.frameLength * sizeof(float));
    if (!_engine) {
        _engine = [AVAudioEngine new];
        _player = [AVAudioPlayerNode new];
        [_engine attachNode:_player];
        [_engine connect:_player to:_engine.mainMixerNode format:format];
    }
    [_player scheduleBuffer:buffer atTime:nil options:AVAudioPlayerNodeBufferLoops completionHandler:nil];
    if (![_engine startAndReturnError:error]) return NO;
    [_player play];

    MPRemoteCommandCenter *center = MPRemoteCommandCenter.sharedCommandCenter;
    [self add:center.togglePlayPauseCommand name:@"press1"];
    [self add:center.playCommand name:@"press1"];
    [self add:center.pauseCommand name:@"press1"];
    [self add:center.nextTrackCommand name:@"press2"];
    [self add:center.previousTrackCommand name:@"press3"];
    MPNowPlayingInfoCenter.defaultCenter.nowPlayingInfo =
        @{MPMediaItemPropertyTitle : @"AirPods Mouse", MPNowPlayingInfoPropertyPlaybackRate : @1.0};
    [self startWatchingVolume];
    return YES;
}

- (void)add:(MPRemoteCommand *)command name:(NSString *)name {
    command.enabled = YES;
    __weak MouseController *weakSelf = self;
    id token = [command addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *event) {
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf fire:name]; });
        return MPRemoteCommandHandlerStatusSuccess;
    }];
    [_targets addObject:@[ command, token ]];
}

- (void)fire:(NSString *)name {
    // Some AirPods send both "play" and "toggle" for one press; ignore the echo.
    if (_lastPressDate && -_lastPressDate.timeIntervalSinceNow <= 0.25) return;
    _lastPressDate = [NSDate date];
    [self perform:[GestureKeys() indexOfObject:name]];
}

- (void)stopButtons {
    [self stopWatchingVolume];
    for (NSArray *pair in _targets) [(MPRemoteCommand *)pair[0] removeTarget:pair[1]];
    [_targets removeAllObjects];
    [_player stop];
    [_engine stop];
    MPNowPlayingInfoCenter.defaultCenter.nowPlayingInfo = nil;
    [AVAudioSession.sharedInstance setActive:NO
                                 withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation
                                       error:nil];
}

@end

@interface AppDelegate : UIResponder <UIApplicationDelegate>
@property(nonatomic, strong) UIWindow *window;
@end

@implementation AppDelegate
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options {
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    self.window.rootViewController = [MouseController new];
    [self.window makeKeyAndVisible];
    return YES;
}
@end

int main(int argc, char *argv[]) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([AppDelegate class]));
    }
}
