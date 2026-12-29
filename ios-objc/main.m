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

@interface MouseController : UIViewController <CMHeadphoneMotionManagerDelegate>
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
    UISlider *_sliders[3];  // sensitivity, scroll speed (log2), buffer
    UILabel *_sliderLabels[3];
    UIStackView *_controls;
    UISwitch *_autoSwitch;
    UIImpactFeedbackGenerator *_feedback;
    BOOL _scrolling, _calibrating;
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
    NSArray *ranges = @[ @[ @0.4, @3, @1 ], @[ @(log2(0.1)), @(log2(10)), @0 ], @[ @1, @20, @5 ] ];
    _controls = [UIStackView new];
    _controls.axis = UILayoutConstraintAxisVertical;
    _controls.spacing = 6;
    for (int i = 0; i < 3; i++) {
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
    UILabel *help = [self label:@"Turn → move cursor (hold still = cursor stays)\n"
                                 "Press AirPods stem once → left click\n"
                                 "Press twice → right click\nPress three times → double-click\n"
                                 "You can leave the app once it is streaming, but don't play music or video."];
    help.textColor = UIColor.secondaryLabelColor;
    help.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCallout];

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[
        title, heading, _list, _addButton, autoRow, _startButton, _recenterButton, _scrollButton, _calibrateButton,
        _pauseButton, clicks, _controls,
        _headphones, _status, _angles, _lastClick, help
    ]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 12;
    stack.translatesAutoresizingMaskIntoConstraints = NO;

    UIScrollView *scroll = [UIScrollView new];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    [self.view addSubview:scroll];
    [scroll addSubview:stack];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    UILayoutGuide *content = scroll.contentLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:safe.topAnchor],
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

- (void)refresh {
    [_startButton setTitle:_running ? @"Stop" : @"Start" forState:UIControlStateNormal];
    [_pauseButton setTitle:_paused ? @"Resume mouse" : @"Pause mouse" forState:UIControlStateNormal];
    for (UIView *view in @[ _recenterButton, _scrollButton, _calibrateButton, _pauseButton, _leftButton, _rightButton,
                            _controls ])
        view.hidden = !_running;
    [_scrollButton setTitle:_scrolling ? @"Scroll mode: ON (F4)" : @"Scroll mode (F4)" forState:UIControlStateNormal];
    [_calibrateButton setTitle:_calibrating ? @"Capture this spot (F3)" : @"Calibrate (F3)" forState:UIControlStateNormal];
    _addButton.hidden = _running;  // addresses are looked up at Start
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
    NSString *text = slider.tag == 0 ? [NSString stringWithFormat:@"Cursor speed %.2fx", v]
                     : slider.tag == 1 ? [NSString stringWithFormat:@"Scroll speed %.2fx", pow(2, v)]
                                       : [NSString stringWithFormat:@"Scroll buffer %.0f°", v];
    _sliderLabels[slider.tag].text = text;
}

- (void)sliderReleased:(UISlider *)slider {
    NSArray *names = @[ @"sensitivity", @"scroll_speed", @"buffer" ];
    double value = slider.tag == 1 ? pow(2, slider.value) : slider.tag == 2 ? round(slider.value) : slider.value;
    [self send:@{@"set" : names[slider.tag], @"value" : @(value)}];
}

- (void)autoChanged {
    [NSUserDefaults.standardUserDefaults setBool:_autoSwitch.on forKey:@"autoSwitch"];
}

// The selected computer's own settings, so the sliders show what it is using.
- (void)showStatus:(NSDictionary *)reply {
    NSArray *names = @[ @"sensitivity", @"scroll_speed", @"buffer" ];
    for (int i = 0; i < 3; i++) {
        NSNumber *n = reply[names[i]];
        if (![n isKindOfClass:NSNumber.class] || _sliders[i].isTracking) continue;
        _sliders[i].value = i == 1 ? log2(n.doubleValue) : n.doubleValue;
        [self sliderMoved:_sliders[i]];
    }
    _scrolling = [reply[@"scrolling"] boolValue];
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
    [self edit:-1];
}

- (void)holdComputer:(UILongPressGestureRecognizer *)press {
    if (press.state == UIGestureRecognizerStateBegan && !_running) [self edit:press.view.tag];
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
    }]];
    if (i >= 0)
        [alert addAction:[UIAlertAction actionWithTitle:@"Delete" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
            [weakSelf remove:i];
        }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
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
    if (![self isReachable:_current] && NSProcessInfo.processInfo.systemUptime - _startedAt > 6)
        _status.text = [_computers[_current][@"name"] stringByAppendingString:@" isn't answering"];
    else
        _status.text = [@"Streaming to " stringByAppendingString:_computers[_current][@"name"]];
    [self showComputers];
}

- (void)readReplies {
    char buffer[512];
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
            } else {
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
    if (!_motion.isDeviceMotionAvailable) { _status.text = @"Head tracking isn't available on this device"; return; }
    _socket = socket(AF_INET, SOCK_DGRAM, 0);
    if (_socket < 0) { _status.text = @"Network error"; return; }

    memset(_address, 0, sizeof(_address));
    memset(_lastPong, 0, sizeof(_lastPong));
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
    [self startMotion];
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
    [self send:@{@"t" : @(data.timestamp), @"yaw" : @(a.yaw), @"pitch" : @(a.pitch), @"roll" : @(a.roll)}];
    double deg = 180.0 / M_PI;
    _angles.text = [NSString stringWithFormat:@"Yaw %.1f°   Pitch %.1f°   Roll %.1f°",
                                              a.yaw * deg, a.pitch * deg, a.roll * deg];
}

- (void)headphoneMotionManagerDidConnect:(CMHeadphoneMotionManager *)manager {
    dispatch_async(dispatch_get_main_queue(), ^{ self->_headphones.text = @"AirPods head tracking connected"; });
}

- (void)headphoneMotionManagerDidDisconnect:(CMHeadphoneMotionManager *)manager {
    dispatch_async(dispatch_get_main_queue(), ^{ self->_headphones.text = @"Waiting for AirPods…"; });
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
    [self add:center.togglePlayPauseCommand name:@"left_click"];
    [self add:center.playCommand name:@"left_click"];
    [self add:center.pauseCommand name:@"left_click"];
    [self add:center.nextTrackCommand name:@"right_click"];
    [self add:center.previousTrackCommand name:@"double_click"];
    MPNowPlayingInfoCenter.defaultCenter.nowPlayingInfo =
        @{MPMediaItemPropertyTitle : @"AirPods Mouse", MPNowPlayingInfoPropertyPlaybackRate : @1.0};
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
    [self click:name];
}

- (void)stopButtons {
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
