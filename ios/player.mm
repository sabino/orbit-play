#import "player.hpp"
#import "theme.hpp"
#import "preferences.hpp"
#import "diagnostics.hpp"
#import "cast_browser.hpp"
#import <AVFoundation/AVFoundation.h>
#import <GameController/GameController.h>
#import <QuartzCore/QuartzCore.h>

#include "../src/switch/stream/engine.hpp"
#include "cast_sender.hpp"

#include <arpa/inet.h>
#include <algorithm>
#include <array>
#include <cstring>
#include <memory>

NSString *const OrbitControlsPreference = @"OrbitControlsPreference";
NSArray<NSString *> *OrbitControlModes() {
    return @[OrbitText(@"Automatic"), OrbitText(@"Side rails"), OrbitText(@"Compact overlay"), OrbitText(@"Hidden"), OrbitText(@"Bottom dock")];
}

namespace {
NSString *const CastAddressKey = @"OrbitCastAddress";
enum Control { Up, Down, Left, Right, A, B, X, Y, LB, RB, LT, RT, Menu, View, LS, RS, Guide, Count };
enum LayoutMode { Auto, Rails, Overlay, Hidden, Dock };
struct Button { const char* label; Control control; bool right; CGFloat x, y; };
const Button layout[] = {
    {"↑", Up, false, 0, 187}, {"↓", Down, false, 0, 275},
    {"←", Left, false, -44, 231}, {"→", Right, false, 44, 231},
    {"Y", Y, true, 0, 187}, {"A", A, true, 0, 275},
    {"X", X, true, -44, 231}, {"B", B, true, 44, 231},
    {"LB", LB, false, -28, 25}, {"LT", LT, false, 28, 25},
    {"RT", RT, true, -28, 25}, {"RB", RB, true, 28, 25},
    {"View", View, false, -34, 341}, {"Menu", Menu, true, 34, 341},
    {"LS", LS, false, 34, 341}, {"RS", RS, true, -34, 341}
};
CGRect centered(CGFloat x, CGFloat y, CGFloat width, CGFloat height) {
    return CGRectMake(x - width / 2, y - height / 2, width, height);
}

bool parseCastIPv4(NSString *address, in_addr& ip) {
    NSString *trimmed = [address stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return trimmed.length && inet_pton(AF_INET, trimmed.UTF8String, &ip) == 1;
}
}

@interface CloudStick : UIView
@property(nonatomic) float xAxis;
@property(nonatomic) float yAxis;
@end

@implementation CloudStick
- (void)move:(NSSet<UITouch *> *)touches {
    CGPoint p = [[touches anyObject] locationInView:self];
    self.xAxis = std::clamp((float)((p.x - self.bounds.size.width / 2) * 2 / self.bounds.size.width), -1.f, 1.f);
    self.yAxis = std::clamp((float)((self.bounds.size.height / 2 - p.y) * 2 / self.bounds.size.height), -1.f, 1.f);
    [self setNeedsDisplay];
}
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event { [self move:touches]; }
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event { [self move:touches]; }
- (void)reset { self.xAxis = self.yAxis = 0; [self setNeedsDisplay]; }
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event { [self reset]; }
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event { [self reset]; }
- (void)drawRect:(CGRect)rect {
    [[OrbitColor(OrbitRaised) colorWithAlphaComponent:.88] setFill];
    [[UIBezierPath bezierPathWithOvalInRect:self.bounds] fill];
    CGFloat radius = self.bounds.size.width / 5;
    CGFloat span = self.bounds.size.width / 4;
    CGFloat x = self.bounds.size.width / 2 + self.xAxis * span;
    CGFloat y = self.bounds.size.height / 2 - self.yAxis * span;
    [[OrbitColor(OrbitHighlight) colorWithAlphaComponent:.80] setFill];
    [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(x - radius, y - radius, 2 * radius, 2 * radius)] fill];
}
@end

@interface OrbitExternalScreen : UIViewController
@property(nonatomic, weak) AVSampleBufferDisplayLayer *video;
@end

@implementation OrbitExternalScreen
- (void)loadView {
    self.view = [UIView new];
    self.view.backgroundColor = [UIColor blackColor];
    self.view.clipsToBounds = YES;
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    self.video.frame = self.view.bounds;
}
@end

@implementation CloudPlayer {
    gnx::XboxAuth *_auth;
    gnx::Game _game;
    std::unique_ptr<gnx::stream::Engine> _engine;
    AVSampleBufferDisplayLayer *_display;
    CADisplayLink *_clock;
    UILabel *_status, *_externalNotice, *_statsText;
    UIButton *_settings, *_statsButton, *_castButton;
    UIView *_statsPanel;
    NSTimer *_statsTimer;
    gnx::stream::Engine::VideoStats _previousStats;
    CFTimeInterval _statsSampleTime, _wifiSampleTime;
    NSNumber *_wifiRSSI;
    BOOL _wifiSampling;
    UIWindow *_externalWindow;
    OrbitExternalScreen *_externalController;
    OrbitCastBrowser *_castBrowser;
    std::shared_ptr<gnx::stream::CastSender> _cast;
    NSString *_castError, *_manualCastAddress;
    BOOL _findingCast, _castPlaying;
    BOOL _browsing, _ending, _started;
    NSMutableArray<UIButton *> *_buttons;
    CloudStick *_left;
    CloudStick *_right;
    UIButton *_done;
    UIButton *_toggle;
    UIButton *_guide;
    UIView *_frame;
    BOOL _held[Count];
    BOOL _physicalMenu;
    LayoutMode _mode;
}

- (instancetype)initWithAuth:(gnx::XboxAuth&)auth game:(const gnx::Game&)game {
    self = [super init];
    if (self) { _auth = &auth; _game = game; }
    return self;
}

- (UIButton *)button:(NSString *)title action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.titleLabel.font = [UIFont boldSystemFontOfSize:15];
    button.titleLabel.adjustsFontSizeToFitWidth = YES;
    button.titleLabel.minimumScaleFactor = .75;
    button.contentEdgeInsets = UIEdgeInsetsMake(0, 4, 0, 4);
    button.tintColor = OrbitColor(OrbitForeground);
    button.backgroundColor = OrbitColor(OrbitRaised);
    button.layer.cornerRadius = 12;
    [button setTitle:title forState:UIControlStateNormal];
    if (action) [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:button];
    return button;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = OrbitColor(OrbitCanvas);
    _display = [NSClassFromString(@"AVSampleBufferDisplayLayer") layer];
    _display.videoGravity = AVLayerVideoGravityResizeAspect;
    _frame = [UIView new];
    _frame.clipsToBounds = YES;
    _frame.backgroundColor = OrbitColor(OrbitField);
    [self.view addSubview:_frame];
    [_frame.layer addSublayer:_display];
    _done = [self button:(_auth ? OrbitText(@"Leave game") : OrbitText(@"Done")) action:@selector(confirmExit)];
    _toggle = [self button:OrbitText(@"Controls") action:@selector(toggleControls)];
    _settings = [self button:OrbitText(@"Options") action:@selector(openPreferences)];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(preferencesChanged:)
        name:OrbitPreferencesChanged object:nil];
    _status = [UILabel new];
    _status.textColor = OrbitColor(OrbitForeground);
    _status.textAlignment = NSTextAlignmentCenter;
    _status.numberOfLines = 3;
    _status.text = _auth ? OrbitText(@"Requesting Xbox Cloud session…") : OrbitText(@"Game picture");
    [self.view addSubview:_status];
    _externalNotice = [UILabel new];
    _externalNotice.textColor = OrbitColor(OrbitForeground);
    _externalNotice.textAlignment = NSTextAlignmentCenter;
    _externalNotice.hidden = YES;
    [self.view addSubview:_externalNotice];
    _statsButton = [self button:OrbitText(@"Stats") action:@selector(toggleStats)];
    _statsButton.accessibilityLabel = OrbitText(@"Nerd stats");
    if (_auth) {
        _castBrowser = [OrbitCastBrowser new];
        _castButton = [self button:OrbitText(@"Chromecast") action:@selector(castPressed)];
    }
    _statsPanel = [UIView new];
    _statsPanel.hidden = YES;
    _statsPanel.userInteractionEnabled = NO;
    _statsPanel.layer.cornerRadius = 8;
    [self.view addSubview:_statsPanel];
    _statsText = [UILabel new];
    _statsText.numberOfLines = 3;
    _statsText.adjustsFontSizeToFitWidth = YES;
    _statsText.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightMedium];
    [_statsPanel addSubview:_statsText];

    _buttons = [NSMutableArray new];
    for (const auto& spec : layout) {
        UIButton *button = [self button:@(spec.label) action:NULL];
        button.tag = spec.control;
        [button addTarget:self action:@selector(press:) forControlEvents:UIControlEventTouchDown];
        [button addTarget:self action:@selector(releaseButton:) forControlEvents:
            UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
        [_buttons addObject:button];
    }
    _guide = [self button:OrbitText(@"Guide") action:NULL];
    _guide.tag = Guide;
    [_guide addTarget:self action:@selector(press:) forControlEvents:UIControlEventTouchDown];
    [_guide addTarget:self action:@selector(releaseButton:) forControlEvents:
        UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    _left = [CloudStick new];
    _right = [CloudStick new];
    _left.opaque = _right.opaque = NO;
    _left.backgroundColor = _right.backgroundColor = [UIColor clearColor];
    [self.view addSubview:_left];
    [self.view addSubview:_right];
    _mode = (LayoutMode)std::clamp((int)[[NSUserDefaults standardUserDefaults] integerForKey:OrbitControlsPreference], 0, 4);
    [self preferencesChanged:nil];
}

- (void)preferencesChanged:(NSNotification *)notification {
    if ([notification.object isEqual:OrbitShowStatsPreference]) {
        [self updateStatsVisibility];
        return;
    }
    _mode = (LayoutMode)std::clamp((int)[[NSUserDefaults standardUserDefaults] integerForKey:OrbitControlsPreference], 0, 4);
    [_done setTitle:OrbitText(_auth ? @"Leave game" : @"Done") forState:UIControlStateNormal];
    _done.accessibilityLabel = OrbitText(_auth ? @"End stream" : @"Done");
    [_guide setTitle:OrbitText(@"Guide") forState:UIControlStateNormal];
    [_settings setTitle:OrbitText(@"Options") forState:UIControlStateNormal];
    [_toggle setTitle:OrbitText(@"Controls") forState:UIControlStateNormal];
    self.view.backgroundColor = OrbitColor(OrbitCanvas);
    _frame.backgroundColor = OrbitColor(OrbitField);
    _status.textColor = OrbitColor(OrbitForeground);
    _externalNotice.textColor = OrbitColor(OrbitSecondary);
    _statsText.textColor = OrbitColor(OrbitForeground);
    _statsPanel.backgroundColor = [OrbitColor(OrbitSurface) colorWithAlphaComponent:.94];
    [_statsButton setTitle:OrbitText(@"Stats") forState:UIControlStateNormal];
    _statsButton.accessibilityLabel = OrbitText(@"Nerd stats");
    for (UIButton *button in _buttons) {
        button.backgroundColor = OrbitColor(OrbitRaised);
        button.tintColor = OrbitColor(OrbitForeground);
    }
    for (UIButton *button in @[_done, _guide, _toggle, _settings]) {
        button.backgroundColor = OrbitColor(OrbitSurface);
        button.tintColor = OrbitColor(OrbitHighlight);
    }
    _settings.backgroundColor = OrbitColor(OrbitAction);
    _settings.tintColor = OrbitColor(OrbitOnAction);
    [_left setNeedsDisplay];
    [_right setNeedsDisplay];
    if (!_auth) _status.text = OrbitText(@"Game picture");
    _externalNotice.text = OrbitText(@"Game picture on external display");
    [self updateCastButton];
    [self updateStatsVisibility];
    [self showControls];
    if (_started) [self syncExternalDisplay];
}

- (LayoutMode)effectiveMode {
    if (_mode != Auto) return _mode;
    return OrbitConnectedPad().extendedGamepad ? Hidden : Dock;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    const CGFloat w = self.view.bounds.size.width, h = self.view.bounds.size.height;
    const auto mode = [self effectiveMode];
    const CGFloat dock = mode == Dock ? std::min<CGFloat>(222, h * .32) : 48;
    const CGFloat rail = mode == Rails ? std::min<CGFloat>(144, w * .17) : 0;
    const CGFloat pictureWidth = std::min<CGFloat>(w - 2 * rail, (h - dock - 8) * 16 / 9);
    const CGFloat pictureHeight = pictureWidth * 9 / 16;
    _frame.frame = centered(w / 2, (h - dock) / 2, pictureWidth, pictureHeight);
    if (!_externalWindow) _display.frame = _frame.bounds;
    _status.frame = centered(w / 2, (h - dock) / 2, pictureWidth - 32, 88);
    _externalNotice.frame = _status.frame;
    _statsButton.frame = centered(w / 2, 24, 108, 36);
    _castButton.frame = centered(w / 2 + 128, 24, 132, 36);
    _statsPanel.frame = centered(w / 2, 81, std::min<CGFloat>(410, w - 32), 70);
    _statsText.frame = CGRectMake(10, 4, _statsPanel.bounds.size.width - 20, 62);
    _done.frame = centered(w / 2 - 186, h - 27, 112, 42);
    _guide.frame = centered(w / 2 - 62, h - 27, 112, 42);
    _toggle.frame = centered(w / 2 + 62, h - 27, 112, 42);
    _settings.frame = centered(w / 2 + 186, h - 27, 112, 42);

    if (mode == Dock) {
        const CGFloat scale = std::min<CGFloat>(1, std::min<CGFloat>(w / 925, (dock - 54) / 168));
        const CGFloat y = h - dock + (dock - 54) / 2;
        const CGFloat offset = 43 * scale;
        // Each half fits an analog stick, four-way cluster and shoulder pair.
        // The center carries secondary buttons and leaves the full picture clear.
        const CGPoint positions[Count] = {
            {w * .20f, y - offset}, {w * .20f, y + offset},
            {w * .20f - offset, y}, {w * .20f + offset, y},
            {w * .80f, y + offset}, {w * .80f + offset, y},
            {w * .80f - offset, y}, {w * .80f, y - offset},
            {w * .31f, y - 45 * scale}, {w * .69f, y - 45 * scale},
            {w * .38f, y - 45 * scale}, {w * .62f, y - 45 * scale},
            {w * .58f, y + 37 * scale}, {w * .42f, y + 37 * scale},
            {w * .31f, y + 37 * scale}, {w * .69f, y + 37 * scale},
            {w / 2, h - 27}
        };
        for (size_t i = 0; i < sizeof layout / sizeof *layout; ++i) {
            const CGPoint p = positions[layout[i].control];
            const BOOL wide = layout[i].control == Menu || layout[i].control == View;
            _buttons[i].frame = centered(p.x, p.y, (wide ? 56 : 42) * scale, 42 * scale);
            _buttons[i].alpha = 1;
        }
        _left.frame = centered(w * .073f, y, 88 * scale, 88 * scale);
        _right.frame = centered(w * .927f, y, 88 * scale, 88 * scale);
        _left.alpha = _right.alpha = 1;
        return;
    }

    const CGFloat side = rail ? rail / 2 : 77;
    const CGFloat scale = std::min<CGFloat>(1, std::min<CGFloat>(side / 70, (h - 74) / 380));
    const CGFloat top = (h - 54 - 366 * scale) / 2;
    for (size_t i = 0; i < sizeof layout / sizeof *layout; ++i) {
        const auto& spec = layout[i];
        _buttons[i].frame = centered((spec.right ? w - side : side) + spec.x * scale,
            top + spec.y * scale, 42 * scale, 42 * scale);
        _buttons[i].alpha = mode == Overlay ? 0.62 : 1;
    }
    _left.frame = centered(side, top + 103 * scale, 88 * scale, 88 * scale);
    _right.frame = centered(w - side, top + 103 * scale, 88 * scale, 88 * scale);
    _left.alpha = _right.alpha = mode == Overlay ? 0.62 : 1;
}

- (BOOL)prefersStatusBarHidden { return YES; }

- (void)toggleStats { OrbitSetShowStats(!OrbitShowStats()); }

- (void)updateStatsVisibility {
    BOOL visible = OrbitShowStats();
    _statsPanel.hidden = !visible;
    _statsButton.tintColor = OrbitColor(visible ? OrbitOnAction : OrbitHighlight);
    _statsButton.backgroundColor = OrbitColor(visible ? OrbitAction : OrbitSurface);
    _statsButton.accessibilityValue = OrbitText(visible ? @"On" : @"Off");
    if (visible && _started && !_browsing && !_ending) {
        if (_statsTimer) return;
        _statsSampleTime = _wifiSampleTime = 0;
        [self sampleStats:nil];
        _statsTimer = [NSTimer scheduledTimerWithTimeInterval:1 target:self
            selector:@selector(sampleStats:) userInfo:nil repeats:YES];
    } else {
        [_statsTimer invalidate];
        _statsTimer = nil;
    }
}

- (void)sampleStats:(NSTimer *)timer {
    auto now = CACurrentMediaTime();
    if (!_wifiSampling && (!_wifiSampleTime || now - _wifiSampleTime >= 5)) {
        _wifiSampleTime = now;
        _wifiSampling = YES;
        __weak CloudPlayer *weakSelf = self;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            NSNumber *signal = OrbitWiFiRSSI();
            dispatch_async(dispatch_get_main_queue(), ^{
                CloudPlayer *player = weakSelf;
                if (!player) return;
                player->_wifiRSSI = signal;
                player->_wifiSampling = NO;
            });
        });
    }

    NSString *wifi = _wifiRSSI ? [NSString stringWithFormat:@"%@ dBm", _wifiRSSI] : OrbitText(@"Unavailable");
    NSString *wifiLine = [NSString stringWithFormat:OrbitText(@"Wi-Fi signal · %@"), wifi];
    if (!_engine || _engine->state() != gnx::stream::EngineState::Streaming) {
        _statsText.text = [NSString stringWithFormat:@"%@\n%@", OrbitText(@"Waiting for stream data"), wifiLine];
        _statsSampleTime = 0;
        return;
    }
    auto stats = _engine->video_stats();
    double dt = _statsSampleTime ? now - _statsSampleTime : 0;
    NSString *fps = dt > 0
        ? [NSString localizedStringWithFormat:@"%.0f fps", (stats.submitted - _previousStats.submitted) / dt]
        : @"— fps";
    NSString *rate = dt > 0 && stats.bytes >= _previousStats.bytes
        ? [NSString localizedStringWithFormat:@"%.1f Mbps", (stats.bytes - _previousStats.bytes) * 8.0 / dt / 1e6]
        : @"— Mbps";
    NSString *loss = stats.loss_fraction < 0 ? @"—"
        : [NSString localizedStringWithFormat:@"%.1f%%", stats.loss_fraction * (100.0 / 256)];
    NSString *first = [NSString localizedStringWithFormat:OrbitText(@"%d × %d · %@ · %@"),
        _engine->video_width(), _engine->video_height(), fps, rate];
    NSString *second = stats.idle_ms > 1000
        ? [NSString localizedStringWithFormat:OrbitText(@"No video packets for %.1f s"), stats.idle_ms / 1000.0]
        : [NSString localizedStringWithFormat:OrbitText(@"Packet loss %@ · %u dropped frames"), loss, stats.dropped];
    _statsText.text = [NSString stringWithFormat:@"%@\n%@\n%@", first, second, wifiLine];
    _previousStats = stats;
    _statsSampleTime = now;
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (_ending) return;
    if (_started) {
        [self updateStatsVisibility];
        return;
    }
    _started = YES;
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(backgrounded:)
        name:UIApplicationDidEnterBackgroundNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(controllerConnected:)
        name:GCControllerDidConnectNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(controllerDisconnected:)
        name:GCControllerDidDisconnectNotification object:nil];
    for (GCController *controller in [NSClassFromString(@"GCController") controllers])
        [self configureController:controller];
    for (NSString *event in @[UIScreenDidConnectNotification, UIScreenDidDisconnectNotification,
                               UIScreenModeDidChangeNotification]) {
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(externalScreenChanged:)
            name:event object:nil];
    }
    [self syncExternalDisplay];
    [self updateStatsVisibility];
    if (!_auth) return;
    [UIApplication sharedApplication].idleTimerDisabled = YES;

    AVAudioSession *audio = [NSClassFromString(@"AVAudioSession") sharedInstance];
    [audio setCategory:AVAudioSessionCategoryPlayback error:nil];
    [audio setActive:YES error:nil];
    try {
        _engine.reset(new gnx::stream::Engine(*_auth, (__bridge void *)_display));
        auto tier = std::array{gnx::QualityTier::P720, gnx::QualityTier::P1080,
                               gnx::QualityTier::P1080HQ}[OrbitStreamResolution()];
        _engine->set_stream_preferences(OrbitStreamFPS(), OrbitStreamBitrate());
        _engine->start(_game.title_id, tier, "en-US", _game.needs_ad_offering());
        _clock = [NSClassFromString(@"CADisplayLink") displayLinkWithTarget:self selector:@selector(tick:)];
        [_clock addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
    } catch (const std::exception&) {
        _status.text = OrbitText(@"Could not start the Xbox Cloud stream.");
    }
}

- (void)controllerConnected:(NSNotification *)note { [self configureController:note.object]; [self showControls]; }
- (void)controllerDisconnected:(NSNotification *)note { [self showControls]; }

- (void)configureController:(GCController *)controller {
    if ([controller.extendedGamepad respondsToSelector:NSSelectorFromString(@"buttonMenu")]) return;
    __weak CloudPlayer *weakSelf = self;
    controller.controllerPausedHandler = ^(GCController *sender) {
        dispatch_async(dispatch_get_main_queue(), ^{
            CloudPlayer *player = weakSelf;
            if (player && sender == OrbitConnectedPad()) player->_physicalMenu = YES;
        });
    };
}

- (void)tick:(CADisplayLink *)clock {
    if (!_engine) return;
    _engine->pump_video();
    [self updateCast];
    auto state = _engine->state();
    if (state == gnx::stream::EngineState::Streaming) {
        _status.hidden = YES;
        if (self.didStartPlaying) {
            void (^callback)(void) = self.didStartPlaying;
            self.didStartPlaying = nil;
            callback();
        }
        bool focused = !_browsing && !self.presentedViewController;
        _engine->send_gamepad(focused ? [self gamepad] : gnx::xcloud::GamepadFrame{});
        _externalNotice.hidden = !_externalWindow && !_castPlaying;
        _physicalMenu = NO;
        return;
    }
    _status.hidden = NO;
    _externalNotice.hidden = YES;
    if (state == gnx::stream::EngineState::Failed) {
        [self endCast];
        _status.text = OrbitText(@"The Xbox Cloud stream ended with an error.");
        NSString *stage = OrbitText(@(_engine->status().c_str()));
        if (stage.length) _status.text = [NSString stringWithFormat:@"%@\n%@", _status.text, stage];
        [_clock invalidate];
        _clock = nil;
        if (_browsing) [self exitStream];
    } else if (state == gnx::stream::EngineState::Stopped) {
        [self endCast];
        _status.text = OrbitText(@"Xbox Cloud ended the session.");
        [_clock invalidate];
        _clock = nil;
        if (_browsing) [self exitStream];
    } else {
        NSString *stage = OrbitText(@(_engine->status().c_str()));
        if (stage.length && ![_status.text isEqualToString:stage]) _status.text = stage;
    }
}

- (gnx::xcloud::GamepadFrame)gamepad {
    auto pad = OrbitPadFrame(OrbitConnectedPad());
    pad.a |= _held[A]; pad.b |= _held[B]; pad.x |= _held[X]; pad.y |= _held[Y];
    pad.dpad_up |= _held[Up]; pad.dpad_down |= _held[Down];
    pad.dpad_left |= _held[Left]; pad.dpad_right |= _held[Right];
    pad.left_shoulder |= _held[LB]; pad.right_shoulder |= _held[RB];
    if (_held[LT]) pad.left_trigger = 1;
    if (_held[RT]) pad.right_trigger = 1;
    pad.left_thumb |= _held[LS]; pad.right_thumb |= _held[RS];
    pad.nexus |= _held[Guide];
    pad.menu |= _held[Menu] || _physicalMenu; pad.view |= _held[View];
    if (_left.xAxis || _left.yAxis) {
        pad.left_x = _left.xAxis;
        pad.left_y = _left.yAxis;
    }
    if (_right.xAxis || _right.yAxis) {
        pad.right_x = _right.xAxis;
        pad.right_y = _right.yAxis;
    }
    return pad;
}

- (void)press:(UIButton *)button { _held[button.tag] = YES; }
- (void)releaseButton:(UIButton *)button { _held[button.tag] = NO; }

- (void)showControls {
    const BOOL show = [self effectiveMode] != Hidden;
    _guide.hidden = !show;
    if (!show) _held[Guide] = NO;
    for (UIButton *button in _buttons) {
        button.hidden = !show;
        if (button.hidden) _held[button.tag] = NO;
    }
    _left.hidden = _right.hidden = !show;
    if (!show) {
        _left.xAxis = _left.yAxis = _right.xAxis = _right.yAxis = 0;
    }
    [self.view setNeedsLayout];
}

- (void)toggleControls {
    [self clearInput];
    OrbitPresentMenu(self, OrbitText(@"Touch controls"), nil, OrbitControlModes(), _mode, NO, ^(NSUInteger index) {
        [[NSUserDefaults standardUserDefaults] setInteger:index forKey:OrbitControlsPreference];
        [[NSNotificationCenter defaultCenter] postNotificationName:OrbitPreferencesChanged object:OrbitControlsPreference];
    });
}
- (void)openPreferences {
    if (self.presentedViewController) return;
    [self clearInput];
    OrbitPreferences *preferences = [OrbitPreferences new];
    preferences.inGame = YES;
    if (_auth && self.didBrowseLibrary) {
        __weak CloudPlayer *weakSelf = self;
        preferences.browseLibrary = ^{ [weakSelf browseLibrary]; };
    }
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:preferences];
    nav.modalPresentationStyle = UIModalPresentationOverFullScreen;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)clearInput {
    std::fill(std::begin(_held), std::end(_held), NO);
    _physicalMenu = NO;
    [_left reset];
    [_right reset];
}

- (BOOL)isBrowsing { return _browsing; }

- (void)prepareToResume {
    _browsing = NO;
    [self clearInput];
    if (_engine) _engine->request_keyframe();
}

- (void)browseLibrary {
    if (_ending || _browsing) return;
    [self clearInput];
    _browsing = YES;
    [self updateStatsVisibility];
    UIViewController *presenter = self.presentingViewController;
    [presenter dismissViewControllerAnimated:YES completion:^{
        if (!_ending && self.didBrowseLibrary) self.didBrowseLibrary();
    }];
}

- (void)externalScreenChanged:(NSNotification *)notice {
    dispatch_async(dispatch_get_main_queue(), ^{ if (!_ending) [self syncExternalDisplay]; });
}

- (void)updateCastButton {
    NSString *label = _castPlaying ? @"Stop casting" : (_findingCast || _cast) ? @"Connecting…" : @"Chromecast";
    [_castButton setTitle:OrbitText(label) forState:UIControlStateNormal];
    _castButton.backgroundColor = OrbitColor(_castPlaying ? OrbitAction : OrbitSurface);
    _castButton.tintColor = OrbitColor(_castPlaying ? OrbitOnAction : OrbitHighlight);
}

- (void)castNotice:(NSString *)message {
    if (_ending) return;
    if (self.presentedViewController) { _castError = message; return; }
    [self clearInput];
    OrbitPresentMenu(self, OrbitText(@"Chromecast"), OrbitText(message), @[], NSNotFound, NO, nil);
}

- (void)castPressed {
    if (_ending || !_engine || self.presentedViewController) return;
    if (_cast || _findingCast) { [self endCast]; return; }
    if (_castError) {
        NSString *message = _castError;
        _castError = nil;
        [self castNotice:message];
        return;
    }
    _findingCast = YES;
    [self updateCastButton];
    __weak CloudPlayer *weakSelf = self;
    [_castBrowser discover:^(NSArray<NSNetService *> *devices) { [weakSelf chooseCastDevice:devices]; }];
}

- (void)chooseCastDevice:(NSArray<NSNetService *> *)devices {
    if (_ending) return;
    _findingCast = NO;
    [self updateCastButton];
    NSMutableArray<NSString *> *labels = [NSMutableArray new];
    for (NSNetService *device in devices) {
        NSData *txt = device.TXTRecordData;
        NSData *name = txt ? [NSClassFromString(@"NSNetService") dictionaryFromTXTRecordData:txt][@"fn"] : nil;
        NSString *friendly = name ? [[NSString alloc] initWithData:name encoding:NSUTF8StringEncoding] : nil;
        [labels addObject:friendly.length ? friendly : device.name];
    }
    NSString *saved = [[NSUserDefaults standardUserDefaults] stringForKey:CastAddressKey];
    if (saved.length) [labels addObject:[saved isEqualToString:@"127.0.0.1"] ? OrbitText(@"Connect via USB relay") :
        [NSString stringWithFormat:OrbitText(@"Connect to %@"), saved]];
    [labels addObject:OrbitText(@"Enter IP address")];
    [self clearInput];
    __weak CloudPlayer *weakSelf = self;
    NSString *message = devices.count ? @"Choose a display" : @"No Chromecast found automatically.";
    OrbitPresentMenu(self, OrbitText(@"Chromecast"), OrbitText(message), labels, NSNotFound, NO,
        ^(NSUInteger index) {
            if (index < devices.count) [weakSelf connectCast:devices[index]];
            else if (saved.length && index == devices.count) [weakSelf connectCastIPv4:saved];
            else [weakSelf enterCastAddress];
        });
}

- (void)enterCastAddress {
    UIAlertController *prompt = [UIAlertController alertControllerWithTitle:OrbitText(@"Enter IP address")
        message:OrbitText(@"Enter the Chromecast's IPv4 address on this network.")
        preferredStyle:UIAlertControllerStyleAlert];
    [prompt addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
        field.placeholder = @"192.168.0.10";
        field.text = [[NSUserDefaults standardUserDefaults] stringForKey:CastAddressKey];
        [field addTarget:self action:@selector(castAddressChanged:) forControlEvents:UIControlEventEditingChanged];
    }];
    [prompt addAction:[UIAlertAction actionWithTitle:OrbitText(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    __weak UIAlertController *weakPrompt = prompt;
    UIAlertAction *connect = [UIAlertAction actionWithTitle:OrbitText(@"Connect") style:UIAlertActionStyleDefault
        handler:^(UIAlertAction *unused) { [self connectCastIPv4:weakPrompt.textFields.firstObject.text]; }];
    in_addr address{};
    connect.enabled = parseCastIPv4(prompt.textFields.firstObject.text, address);
    [prompt addAction:connect];
    [self presentViewController:prompt animated:YES completion:nil];
}

- (void)castAddressChanged:(UITextField *)field {
    UIAlertController *prompt = (UIAlertController *)self.presentedViewController;
    in_addr address{};
    prompt.actions.lastObject.enabled = parseCastIPv4(field.text, address);
}

- (void)connectCastIPv4:(NSString *)address {
    if (_ending || !_engine) return;
    sockaddr_in endpoint{};
    endpoint.sin_len = sizeof(endpoint);
    endpoint.sin_family = AF_INET;
    endpoint.sin_port = htons(8009);
    NSString *trimmed = [address stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!parseCastIPv4(trimmed, endpoint.sin_addr)) {
        _castError = @"Enter a valid IPv4 address.";
        return;
    }
    _manualCastAddress = trimmed;
    [self startCast:[NSData dataWithBytes:&endpoint length:sizeof(endpoint)]];
}

- (void)connectCast:(NSNetService *)device {
    if (_ending || !_engine) return;
    _findingCast = YES;
    [self updateCastButton];
    __weak CloudPlayer *weakSelf = self;
    [_castBrowser resolve:device result:^(NSData *address) { [weakSelf startCast:address]; }];
}

- (void)startCast:(NSData *)address {
    if (_ending || !_engine) return;
    _findingCast = NO;
    if (!address.length || address.length > sizeof(sockaddr_storage)) {
        [self updateCastButton];
        [self castNotice:@"Could not reach the Cast receiver."];
        return;
    }
    sockaddr_storage endpoint{};
    std::memcpy(&endpoint, address.bytes, address.length);
    try {
        _cast = std::make_shared<gnx::stream::CastSender>(endpoint, address.length);
        _engine->set_cast_sender(_cast);
        [self updateCastButton];
    } catch (const std::exception&) {
        [self castNotice:@"Could not open the Cast connection."];
        [self updateCastButton];
    }
}

- (void)updateCast {
    if (!_cast) return;
    if (_cast->needs_keyframe()) _engine->request_keyframe();
    using State = gnx::stream::CastSender::State;
    switch (_cast->state()) {
        case State::Playing:
            if (!_castPlaying) {
                _castPlaying = YES;
                if (_manualCastAddress)
                    [[NSUserDefaults standardUserDefaults] setObject:_manualCastAddress forKey:CastAddressKey];
                _engine->set_local_playback(false);
                [self syncExternalDisplay];
                [self updateCastButton];
            }
            break;
        case State::Failed: {
            auto error = _cast->error();
            [self endCast];
            [self castNotice:@(error.c_str())];
            break;
        }
        default: break;
    }
}

- (void)endCast {
    [_castBrowser cancel];
    _findingCast = NO;
    _manualCastAddress = nil;
    if (_cast) _cast->stop();
    if (_engine) _engine->set_cast_sender({});
    _cast.reset();
    if (_castPlaying) {
        _castPlaying = NO;
        if (_engine) {
            _engine->set_local_playback(true);
            _engine->request_keyframe();
        }
        [self syncExternalDisplay];
    }
    [self updateCastButton];
}

- (void)syncExternalDisplay {
    UIScreen *target = nil;
    if (OrbitExternalVideo() && !_castPlaying) {
        for (UIScreen *screen in [UIScreen screens]) {
            if (screen != [UIScreen mainScreen]) { target = screen; break; }
        }
    }
    _frame.hidden = target != nil || _castPlaying;
    _externalNotice.text = OrbitText(_castPlaying ? @"Game picture on Chromecast" : @"Game picture on external display");
    _externalNotice.hidden = _auth && !_status.hidden ? YES : !_frame.hidden;
    if (!_auth) _status.hidden = target != nil;
    if (_externalWindow && _externalWindow.screen == target) {
        _externalWindow.frame = target.bounds;
        [_externalController.view setNeedsLayout];
        return;
    }
    if (!target && !_externalWindow) return;

    [_display removeFromSuperlayer];
    [_display flushAndRemoveImage];
    _externalController.video = nil;
    _externalWindow.hidden = YES;
    _externalWindow = nil;
    _externalController = nil;

    if (target) {
        _externalController = [OrbitExternalScreen new];
        _externalWindow = [[UIWindow alloc] initWithFrame:target.bounds];
        _externalWindow.screen = target;
        _externalWindow.rootViewController = _externalController;
        _externalController.video = _display;
        [_externalController.view.layer addSublayer:_display];
        _display.frame = _externalController.view.bounds;
        _externalWindow.hidden = NO;
    } else {
        [_frame.layer addSublayer:_display];
        _display.frame = _frame.bounds;
    }
    if (_engine) _engine->request_keyframe();
    [self.view setNeedsLayout];
}

- (void)backgrounded:(NSNotification *)note { [self exitStream]; }

- (void)confirmExit {
    if (!_auth) { [self exitStream]; return; }
    if (_ending || self.presentedViewController) return;
    [self clearInput];
    OrbitPresentMenu(self, OrbitText(@"Leave game"), OrbitText(@"End this streaming session?"),
        @[OrbitText(@"Leave game")], NSNotFound, NO, ^(NSUInteger index) { [self exitStream]; });
}

- (void)exitStream {
    if (_ending) return;
    _ending = YES;
    [self stop];
    UIViewController *presenter = self.presentingViewController;
    if (presenter) {
        [presenter dismissViewControllerAnimated:YES completion:nil];
    }
    if (self.didEnd) self.didEnd();
}

- (void)stop {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_clock invalidate];
    _clock = nil;
    [_statsTimer invalidate];
    _statsTimer = nil;
    [self endCast];
    _engine.reset();
    _externalController.video = nil;
    _externalWindow.hidden = YES;
    _externalWindow = nil;
    if (!_auth) return;
    [UIApplication sharedApplication].idleTimerDisabled = NO;
    [[NSClassFromString(@"AVAudioSession") sharedInstance] setActive:NO error:nil];
}

@end
