// Objective-C port of ios/AirPodsMouse/*.swift by the upstream author, so the app
// can be compiled on Windows. Same behaviour, same UDP packets.
#import <AVFoundation/AVFoundation.h>
#import <CoreMotion/CoreMotion.h>
#import <MediaPlayer/MediaPlayer.h>
#import <UIKit/UIKit.h>
#include <netdb.h>
#include <sys/socket.h>
#include <unistd.h>

@interface MouseController : UIViewController <CMHeadphoneMotionManagerDelegate, UITextFieldDelegate>
@end

@implementation MouseController {
    CMHeadphoneMotionManager *_motion;
    AVAudioEngine *_engine;
    AVAudioPlayerNode *_player;
    NSMutableArray *_targets;  // pairs of [command, token]
    NSDate *_lastPressDate;
    int _socket;
    BOOL _running, _paused;
    UITextField *_host, *_port;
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

- (UITextField *)field:(NSString *)placeholder key:(NSString *)key fallback:(NSString *)fallback {
    UITextField *field = [UITextField new];
    field.placeholder = placeholder;
    field.text = [NSUserDefaults.standardUserDefaults stringForKey:key] ?: fallback;
    field.borderStyle = UITextBorderStyleRoundedRect;
    field.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
    field.autocorrectionType = UITextAutocorrectionTypeNo;
    field.delegate = self;
    return field;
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
    _host = [self field:@"PC IP address (e.g. 192.168.1.38)" key:@"pcHost" fallback:@""];
    _port = [self field:@"Port" key:@"pcPort" fallback:@"5005"];
    _startButton = [self button:@"Start" action:@selector(toggleRun)];
    _recenterButton = [self button:@"Bring cursor to screen middle" action:@selector(recenter)];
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
                                 "Keep this app open, and don't play music while using it."];
    help.textColor = UIColor.secondaryLabelColor;
    help.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCallout];

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[
        title, _host, _port, _startButton, _recenterButton, _pauseButton, clicks,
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
    for (UIView *view in @[ _recenterButton, _pauseButton, _leftButton, _rightButton ]) view.hidden = !_running;
    _host.enabled = _port.enabled = !_running;
}

- (BOOL)textFieldShouldReturn:(UITextField *)field {
    [field resignFirstResponder];
    return YES;
}

#pragma mark - Controls

- (void)toggleRun {
    [self.view endEditing:YES];
    if (_running) [self stop];
    else [self start];
}

- (void)start {
    NSString *host = [_host.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    int port = _port.text.intValue;
    if (host.length == 0) { _status.text = @"Enter your PC's IP address"; return; }
    if (port < 1 || port > 65535) { _status.text = @"Port must be a number like 5005"; return; }
    if (!_motion.isDeviceMotionAvailable) { _status.text = @"Head tracking isn't available on this device"; return; }

    struct addrinfo hints = {0}, *result = NULL;
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_DGRAM;
    if (getaddrinfo(host.UTF8String, @(port).stringValue.UTF8String, &hints, &result) != 0 || !result) {
        _status.text = @"Network error: can't use that address";
        return;
    }
    _socket = socket(result->ai_family, result->ai_socktype, result->ai_protocol);
    int failed = _socket < 0 || connect(_socket, result->ai_addr, result->ai_addrlen) != 0;
    freeaddrinfo(result);
    if (failed) { [self closeSocket]; _status.text = @"Network error: can't reach that address"; return; }

    [NSUserDefaults.standardUserDefaults setObject:host forKey:@"pcHost"];
    [NSUserDefaults.standardUserDefaults setObject:_port.text forKey:@"pcPort"];
    [self startMotion];
    _running = YES;
    _paused = NO;
    UIApplication.sharedApplication.idleTimerDisabled = YES;  // keep the screen awake
    _status.text = [NSString stringWithFormat:@"Streaming to %@:%d", host, port];
    NSError *error = nil;
    if (![self startButtons:&error])
        _status.text = [_status.text stringByAppendingFormat:@" (AirPods presses unavailable: %@)", error.localizedDescription];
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
    if (_socket >= 0) close(_socket);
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
    if (data) send(_socket, data.bytes, data.length, 0);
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
