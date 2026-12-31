#import "game_overlay.h"
#import "body_status_view.h"
#import "game_settings.h"
#import "metal_functions.h"
#import "performance_hud.h"
#include "touch_layout.h"

#include <algorithm>
#include <chrono>
#include <cmath>

#include <SDL3/SDL.h>
#include <rex/gpu/graphics_system.h>
#include <rex/settings_registry.h>


namespace {
using Clock = std::chrono::steady_clock;
using namespace std::chrono_literals;

constexpr NSInteger kLeftTrigger = SDL_GAMEPAD_BUTTON_COUNT;
constexpr NSInteger kRightTrigger = SDL_GAMEPAD_BUTTON_COUNT + 1;
constexpr NSInteger kMoveStick = SDL_GAMEPAD_BUTTON_COUNT + 2;
constexpr NSInteger kLookStick = SDL_GAMEPAD_BUTTON_COUNT + 3;
constexpr auto kLetterboxSetting = "gpu.xenos.present_letterbox";

NSString* const kFillDisplayPreference = @"FillDisplay";
// Positions saved for the earlier generic layout, under "TouchLayout", do not fit this one.
NSString* const kTouchLayoutPreference = @"TouchLayoutWrestling";
// 0 for the controls as drawn, up to kMostTransparent, at which they can still be found.
NSString* const kTouchTransparencyPreference = @"TouchTransparency";
constexpr float kMostTransparent = 0.9f;

CGRect ToCGRect(const touch::Rect& rect) {
  return CGRectMake(rect.x, rect.y, rect.width, rect.height);
}

CGPoint KeepControlInside(CGPoint center, CGSize size, CGRect area) {
  const CGFloat halfWidth = std::min(size.width, CGRectGetWidth(area)) / 2;
  const CGFloat halfHeight = std::min(size.height, CGRectGetHeight(area)) / 2;
  return CGPointMake(
      std::clamp(center.x, CGRectGetMinX(area) + halfWidth, CGRectGetMaxX(area) - halfWidth),
      std::clamp(center.y, CGRectGetMinY(area) + halfHeight, CGRectGetMaxY(area) - halfHeight));
}
}  // namespace

@interface GameStick : UIView
@property(nonatomic, copy) void (^movement)(CGPoint);
// Called when a push past the rim starts or stops a run. A stick without it only moves.
@property(nonatomic, copy) void (^running)(BOOL);
@property(nonatomic) BOOL editingLayout;
- (void)reset;
@end

@implementation GameStick {
  __weak UITouch* _finger;
  UIView* _knob;
  CGPoint _vector;
  touch::RunGesture _runGesture;
  BOOL _isRunning;
}

- (instancetype)initWithFrame:(CGRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.backgroundColor = [UIColor colorWithWhite:0.06 alpha:0.34];
    self.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.20].CGColor;
    self.layer.borderWidth = 1;
    self.clipsToBounds = YES;
    _knob = [UIView new];
    _knob.backgroundColor = [UIColor colorWithWhite:1 alpha:0.27];
    _knob.userInteractionEnabled = NO;
    [self addSubview:_knob];
    self.isAccessibilityElement = YES;
  }
  return self;
}

- (void)layoutSubviews {
  [super layoutSubviews];
  CGFloat diameter = CGRectGetWidth(self.bounds);
  self.layer.cornerRadius = diameter * 0.5;
  _knob.bounds = CGRectMake(0, 0, diameter * 0.38, diameter * 0.38);
  _knob.layer.cornerRadius = diameter * 0.19;
  _knob.center = CGPointMake(CGRectGetMidX(self.bounds) + _vector.x * diameter * 0.30,
                            CGRectGetMidY(self.bounds) + _vector.y * diameter * 0.30);
}

- (void)moveFinger:(UITouch*)touch {
  CGPoint point = [touch locationInView:self];
  const CGFloat radius = std::max<CGFloat>(1, CGRectGetWidth(self.bounds) * 0.35);
  _vector = CGPointMake((point.x - CGRectGetMidX(self.bounds)) / radius,
                       (point.y - CGRectGetMidY(self.bounds)) / radius);
  const CGFloat length = std::hypot(_vector.x, _vector.y);
  if (length > 1) {
    _vector.x /= length;
    _vector.y /= length;
  }
  self.movement(_vector);
  if (self.running) {
    const CGFloat diameter = std::max<CGFloat>(1, CGRectGetWidth(self.bounds));
    [self setIsRunning:_runGesture.Update(length * radius / diameter)];
  }
  [self setNeedsLayout];
}

- (void)setIsRunning:(BOOL)isRunning {
  if (_isRunning == isRunning) {
    return;
  }
  _isRunning = isRunning;
  _knob.backgroundColor = isRunning ? [UIColor.systemOrangeColor colorWithAlphaComponent:0.75]
                                    : [UIColor colorWithWhite:1 alpha:0.27];
  self.running(isRunning);
}

- (void)touchesBegan:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
  if (!self.editingLayout && !_finger) {
    _finger = touches.anyObject;
    [self moveFinger:_finger];
  }
}

- (void)touchesMoved:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
  if (_finger && [touches containsObject:_finger]) {
    [self moveFinger:_finger];
  }
}

- (void)touchesEnded:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
  if (_finger && [touches containsObject:_finger]) {
    [self reset];
  }
}

- (void)touchesCancelled:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
  [self touchesEnded:touches withEvent:event];
}

- (void)reset {
  _finger = nil;
  _vector = CGPointZero;
  self.movement(_vector);
  _runGesture.Reset();
  [self setIsRunning:NO];
  [self setNeedsLayout];
}
@end

@implementation GameOverlay {
  rex::gpu::IGraphicsSystem* _graphics;
  SDL_Joystick* _stick;
  SDL_JoystickID _virtualID;
  UIView* _controls;
  PerformanceHUD* _stats;
  BodyStatusView* _leftBodies;
  BodyStatusView* _rightBodies;
  UISegmentedControl* _displayMode;
  UILabel* _shaderBanner;
  Clock::time_point _lastShaderWork;
  UIView* _prebuildScreen;
  UILabel* _prebuildTitle;
  UILabel* _prebuildDetail;
  UIProgressView* _prebuildBar;
  Clock::time_point _prebuildStart;
  UIButton* _layoutButton;
  UIButton* _resetButton;
  UIView* _transparencyPanel;
  UISlider* _transparencySlider;
  UILabel* _transparencyLabel;
  UIButton* _settingsButton;
  UIView* _settingsPanel;
  UILabel* _onTV;
  UIPanGestureRecognizer* _layoutDrag;
  UIView* _draggedControl;
  BOOL _editingLayout;
  NSMutableDictionary<NSString*, NSArray<NSNumber*>*>* _savedPositions;
  GameStick* _move;
  GameStick* _aim;
  BOOL _leftTriggerPressed;
  BOOL _stickRunning;
  NSMutableDictionary<NSNumber*, UIButton*>* _buttons;
  Clock::time_point _lastGamepadCheck;
  Clock::time_point _lastSample;
}

- (instancetype)initWithGraphics:(rex::gpu::IGraphicsSystem&)graphics {
  if ((self = [super initWithFrame:CGRectZero])) {
    _graphics = &graphics;
    __weak GameOverlay* weakOverlay = self;
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.backgroundColor = UIColor.clearColor;

    // In the picture's place while that is on a TV.
    _onTV = [UILabel new];
    _onTV.text = @"กำลังเล่นบนทีวี";
    _onTV.textAlignment = NSTextAlignmentCenter;
    _onTV.textColor = [UIColor colorWithWhite:0.55 alpha:1];
    _onTV.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
    _onTV.backgroundColor = UIColor.blackColor;
    _onTV.hidden = YES;
    [self addSubview:_onTV];

    _stats = [PerformanceHUD new];
    _stats.hidden = [NSUserDefaults.standardUserDefaults boolForKey:kHideStatsPreference];
    _leftBodies = [[BodyStatusView alloc] initOnRight:NO];
    _rightBodies = [[BodyStatusView alloc] initOnRight:YES];
    _shaderBanner = [UILabel new];
    _shaderBanner.backgroundColor = [UIColor colorWithWhite:0.045 alpha:0.60];
    _shaderBanner.textColor = [UIColor colorWithWhite:0.98 alpha:0.96];
    _shaderBanner.textAlignment = NSTextAlignmentCenter;
    _shaderBanner.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightMedium];
    _shaderBanner.layer.cornerRadius = 9;
    _shaderBanner.clipsToBounds = YES;
    _shaderBanner.userInteractionEnabled = NO;
    _shaderBanner.hidden = YES;
    [self addSubview:_shaderBanner];
    [self addSubview:_stats];
    [self addSubview:_leftBodies];
    [self addSubview:_rightBodies];

    // Covers the game while the recorded shaders and pipelines are rebuilt before its first draw.
    _prebuildScreen = [UIView new];
    _prebuildScreen.backgroundColor = UIColor.blackColor;
    _prebuildScreen.userInteractionEnabled = NO;
    _prebuildScreen.hidden = YES;
    _prebuildTitle = [UILabel new];
    _prebuildTitle.text = @"กำลังเตรียมเชเดอร์";
    _prebuildTitle.textColor = [UIColor colorWithWhite:0.98 alpha:0.96];
    _prebuildTitle.textAlignment = NSTextAlignmentCenter;
    _prebuildTitle.font = [UIFont systemFontOfSize:20 weight:UIFontWeightSemibold];
    _prebuildDetail = [UILabel new];
    _prebuildDetail.textColor = [UIColor colorWithWhite:0.75 alpha:0.96];
    _prebuildDetail.textAlignment = NSTextAlignmentCenter;
    _prebuildDetail.numberOfLines = 2;
    _prebuildDetail.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightRegular];
    _prebuildBar = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    _prebuildBar.progressTintColor = [UIColor colorWithWhite:0.92 alpha:1];
    _prebuildBar.trackTintColor = [UIColor colorWithWhite:0.25 alpha:1];
    [_prebuildScreen addSubview:_prebuildTitle];
    [_prebuildScreen addSubview:_prebuildBar];
    [_prebuildScreen addSubview:_prebuildDetail];
    [self addSubview:_prebuildScreen];

    _controls = [UIView new];
    // Each control is blended by itself; blending them as one picture costs a pass over the screen.
    _controls.layer.allowsGroupOpacity = NO;
    [self addSubview:_controls];

    _displayMode = [[UISegmentedControl alloc] initWithItems:@[@"พอดี", @"เต็มจอ"]];
    _displayMode.accessibilityLabel = @"การแสดงภาพ";
    _displayMode.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    _displayMode.backgroundColor = [UIColor colorWithWhite:0.045 alpha:0.60];
    _displayMode.selectedSegmentTintColor = [UIColor colorWithWhite:0.38 alpha:0.75];
    [_displayMode addTarget:self action:@selector(changeDisplayMode:)
           forControlEvents:UIControlEventValueChanged];
    [self addSubview:_displayMode];

    NSUserDefaults* preferences = NSUserDefaults.standardUserDefaults;
    _savedPositions = [[preferences dictionaryForKey:kTouchLayoutPreference] mutableCopy]
        ?: [NSMutableDictionary new];
    // The whole screen unless the player chose the original shape.
    [self setFillDisplay:![preferences objectForKey:kFillDisplayPreference] ||
                         [preferences boolForKey:kFillDisplayPreference]];
    ApplyPictureQuality();
    [self updateDisplayMode];

    _buttons = [NSMutableDictionary new];
    [self addButton:@"A" name:@"จับทุ่ม" alternate:nil action:SDL_GAMEPAD_BUTTON_SOUTH color:UIColor.systemGreenColor];
    [self addButton:@"B" name:@"เหวี่ยง" alternate:@"กดนับ" action:SDL_GAMEPAD_BUTTON_EAST color:UIColor.systemRedColor];
    [self addButton:@"X" name:@"โจมตี" alternate:nil action:SDL_GAMEPAD_BUTTON_WEST color:UIColor.systemBlueColor];
    [self addButton:@"Y" name:@"ไม้ตาย" alternate:nil action:SDL_GAMEPAD_BUTTON_NORTH color:UIColor.systemYellowColor];
    // The arrows taunt.
    [self addButton:nil name:@"↑" alternate:nil action:SDL_GAMEPAD_BUTTON_DPAD_UP color:nil];
    [self addButton:nil name:@"↓" alternate:nil action:SDL_GAMEPAD_BUTTON_DPAD_DOWN color:nil];
    [self addButton:nil name:@"←" alternate:nil action:SDL_GAMEPAD_BUTTON_DPAD_LEFT color:nil];
    [self addButton:nil name:@"→" alternate:nil action:SDL_GAMEPAD_BUTTON_DPAD_RIGHT color:nil];
    [self addButton:@"LB" name:@"เข้า-ออกเวที" alternate:@"หยิบของ" action:SDL_GAMEPAD_BUTTON_LEFT_SHOULDER color:UIColor.systemBlueColor];
    [self addButton:@"RB" name:@"เล็งจุด" alternate:nil action:SDL_GAMEPAD_BUTTON_RIGHT_SHOULDER color:UIColor.systemGreenColor];
    [self addButton:@"LT" name:@"วิ่ง" alternate:nil action:kLeftTrigger color:UIColor.systemBlueColor];
    [self addButton:@"RT" name:@"สวนกลับ" alternate:nil action:kRightTrigger color:UIColor.systemGreenColor];
    [self addButton:@"L3" name:@"สลับเป้า" alternate:nil action:SDL_GAMEPAD_BUTTON_LEFT_STICK color:nil];
    [self addButton:@"R3" name:@"กดสติ๊ก" alternate:nil action:SDL_GAMEPAD_BUTTON_RIGHT_STICK color:nil];
    [self addButton:nil name:@"กลับ" alternate:nil action:SDL_GAMEPAD_BUTTON_BACK color:nil];
    [self addButton:nil name:@"เริ่ม" alternate:@"หยุดเกม" action:SDL_GAMEPAD_BUTTON_START color:nil];

    _move = [GameStick new];
    _aim = [GameStick new];
    _move.tag = kMoveStick;
    _aim.tag = kLookStick;
    _move.accessibilityLabel = @"เดิน";
    _aim.accessibilityLabel = @"เปลี่ยนท่าจับ";
    [_controls addSubview:_move];
    [_controls addSubview:_aim];
    _layoutDrag = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragControl:)];
    _layoutDrag.maximumNumberOfTouches = 1;
    _layoutDrag.enabled = NO;
    [_controls addGestureRecognizer:_layoutDrag];

    _layoutButton = [self toolbarButton:@"แก้ไข" action:@selector(toggleLayoutEditor)];
    _resetButton = [self toolbarButton:@"รีเซ็ต" action:@selector(resetLayout)];
    _resetButton.hidden = YES;
    [self addTransparencyPanel];
    [self showTransparency:[preferences floatForKey:kTouchTransparencyPreference]];
    _settingsButton = [self toolbarButton:nil action:@selector(openSettings)];
    _settingsButton.accessibilityLabel = @"ตั้งค่า";
    _settingsButton.tintColor = UIColor.whiteColor;
    [_settingsButton setImage:[UIImage systemImageNamed:@"gearshape"] forState:UIControlStateNormal];
    _move.movement = ^(CGPoint value) { [weakOverlay moveStick:SDL_GAMEPAD_AXIS_LEFTX to:value]; };
    _move.running = ^(BOOL running) { [weakOverlay setStickRunning:running]; };
    _aim.movement = ^(CGPoint value) { [weakOverlay moveStick:SDL_GAMEPAD_AXIS_RIGHTX to:value]; };
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(clearControls)
                                                name:UIApplicationWillResignActiveNotification object:nil];
    [self refresh];
  }
  return self;
}

// `title` is the letter the game's own prompts show, `name` what the button does in a match
// and `alternate` what else it does, in another situation.
- (void)addButton:(NSString*)title
             name:(NSString*)name
        alternate:(NSString*)alternate
           action:(NSInteger)action
            color:(UIColor*)color {
  UIButton* button = [UIButton buttonWithType:UIButtonTypeCustom];
  button.tag = action;
  NSMutableAttributedString* label = [NSMutableAttributedString new];
  void (^addLine)(NSString*, CGFloat, UIFontWeight, UIColor*) =
      ^(NSString* text, CGFloat size, UIFontWeight weight, UIColor* textColor) {
        [label appendAttributedString:[[NSAttributedString alloc]
            initWithString:label.length ? [@"\n" stringByAppendingString:text] : text
                attributes:@{
                  NSFontAttributeName : [UIFont systemFontOfSize:size weight:weight],
                  NSForegroundColorAttributeName : textColor,
                }]];
      };
  UIColor* accent = color ?: UIColor.whiteColor;
  if (title) {
    addLine(title, 10, UIFontWeightSemibold, accent);
  }
  addLine(name, title ? 12 : 15, UIFontWeightBold, UIColor.whiteColor);
  if (alternate) {
    addLine(alternate, 8, UIFontWeightMedium, [UIColor colorWithWhite:1 alpha:0.8]);
  }
  button.accessibilityLabel = [label.string stringByReplacingOccurrencesOfString:@"\n" withString:@", "];
  [button setAttributedTitle:label forState:UIControlStateNormal];
  button.titleLabel.numberOfLines = 0;
  button.titleLabel.textAlignment = NSTextAlignmentCenter;
  button.backgroundColor = [UIColor colorWithWhite:0.06 alpha:0.42];
  button.layer.borderColor = [accent colorWithAlphaComponent:color ? 0.55 : 0.25].CGColor;
  button.layer.borderWidth = 1;
  button.clipsToBounds = YES;
  [button addTarget:self action:@selector(pressed:) forControlEvents:UIControlEventTouchDown];
  [button addTarget:self action:@selector(released:)
      forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
  _buttons[@(action)] = button;
  [_controls addSubview:button];
}

- (UIButton*)toolbarButton:(NSString*)title action:(SEL)action {
  UIButton* button = [UIButton buttonWithType:UIButtonTypeCustom];
  [button setTitle:title forState:UIControlStateNormal];
  [button setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
  button.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
  button.backgroundColor = [UIColor colorWithWhite:0.045 alpha:0.60];
  button.layer.cornerRadius = 9;
  if (action) {
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
  }
  [self addSubview:button];
  return button;
}

- (void)addTransparencyPanel {
  _transparencyPanel = [UIView new];
  _transparencyPanel.backgroundColor = [UIColor colorWithWhite:0.045 alpha:0.60];
  _transparencyPanel.layer.cornerRadius = 9;
  _transparencyPanel.hidden = YES;
  _transparencyLabel = [UILabel new];
  _transparencyLabel.textColor = UIColor.whiteColor;
  _transparencyLabel.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightSemibold];
  _transparencyLabel.isAccessibilityElement = NO;
  _transparencySlider = [UISlider new];
  _transparencySlider.maximumValue = kMostTransparent;
  _transparencySlider.minimumTrackTintColor = UIColor.whiteColor;
  _transparencySlider.maximumTrackTintColor = [UIColor colorWithWhite:1 alpha:0.30];
  _transparencySlider.accessibilityLabel = @"ความโปร่งใสของปุ่ม";
  [_transparencySlider addTarget:self action:@selector(changeTransparency:)
                forControlEvents:UIControlEventValueChanged];
  [_transparencyPanel addSubview:_transparencyLabel];
  [_transparencyPanel addSubview:_transparencySlider];
  [self addSubview:_transparencyPanel];
}

- (void)showTransparency:(float)transparency {
  transparency = std::isfinite(transparency) ? std::clamp(transparency, 0.0f, kMostTransparent) : 0;
  _controls.alpha = 1 - transparency;
  _transparencySlider.value = transparency;
  _transparencyLabel.text =
      [NSString stringWithFormat:@"โปร่งใส %ld%%", std::lround(transparency * 100)];
}

- (void)changeTransparency:(UISlider*)slider {
  [self showTransparency:slider.value];
  [NSUserDefaults.standardUserDefaults setFloat:slider.value forKey:kTouchTransparencyPreference];
}

- (void)openSettings {
  if (_settingsPanel) {
    return;
  }
  [self clearControls];
  SDL_UpdateJoysticks();
  _controls.hidden = YES;
  __weak GameOverlay* weakOverlay = self;
  _settingsPanel = CreateGameSettingsPanel(NO, !_stats.hidden, ^(BOOL visible) {
    GameOverlay* overlay = weakOverlay;
    if (overlay) {
      overlay->_stats.hidden = !visible;
      [overlay setNeedsLayout];
      [NSUserDefaults.standardUserDefaults setBool:!visible forKey:kHideStatsPreference];
    }
  }, ^{ [weakOverlay closeSettings]; });
  _settingsPanel.frame = self.bounds;
  _settingsPanel.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  [self addSubview:_settingsPanel];
}

- (void)closeSettings {
  [_settingsPanel removeFromSuperview];
  _settingsPanel = nil;
  [self updateTouchGamepad];
}

- (UIView*)hitTest:(CGPoint)point withEvent:(UIEvent*)event {
  UIView* result = [super hitTest:point withEvent:event];
  if (_editingLayout && [result isDescendantOfView:_controls]) {
    return _controls;
  }
  return result == self || result == _controls ? nil : result;
}

- (void)layoutSubviews {
  [super layoutSubviews];
  _controls.frame = self.bounds;
  _onTV.frame = self.bounds;
  const CGRect safe = UIEdgeInsetsInsetRect(self.bounds, self.safeAreaInsets);
  const CGFloat top = CGRectGetMinY(safe) + 8;
  const CGFloat toolbarRight = CGRectGetMaxX(safe) - 8;
  const CGFloat displayX = toolbarRight - 112;
  _stats.frame = CGRectMake(CGRectGetMinX(safe) + 8, top, PerformanceHUD.size.width,
                            PerformanceHUD.size.height);
  _prebuildScreen.frame = self.bounds;
  const CGFloat middle = CGRectGetMidY(self.bounds);
  const CGFloat barWidth = std::min<CGFloat>(360, CGRectGetWidth(safe) - 80);
  _prebuildTitle.frame = CGRectMake(CGRectGetMidX(safe) - 200, middle - 52, 400, 28);
  _prebuildBar.frame = CGRectMake(CGRectGetMidX(safe) - barWidth / 2, middle - 6, barWidth, 4);
  _prebuildDetail.frame = CGRectMake(CGRectGetMidX(safe) - 200, middle + 10, 400, 40);
  _displayMode.frame = CGRectMake(displayX, top, 112, 44);
  _settingsButton.frame = CGRectMake(displayX - 52, top, 44, 44);
  _layoutButton.frame = CGRectMake(_editingLayout ? toolbarRight - 72 : displayX - 132, top, 72, 44);
  _resetButton.frame = CGRectMake(CGRectGetMinX(_layoutButton.frame) - 80, top, 72, 44);
  const CGFloat panelRight = CGRectGetMinX(_resetButton.frame) - 8;
  const CGFloat panelWidth = std::min<CGFloat>(320, panelRight - CGRectGetMaxX(_stats.frame) - 8);
  _transparencyPanel.frame = CGRectMake(panelRight - panelWidth, top, panelWidth, 44);
  _transparencyLabel.frame = CGRectMake(12, 0, 92, 44);

  // In the upper corners: beside the performance display, if it is there, and below the buttons. The
  // controls below them start at about 125 points.
  const CGSize leftSize = _leftBodies.fullSize, rightSize = _rightBodies.fullSize;
  _leftBodies.frame = CGRectMake(
      _stats.hidden ? CGRectGetMinX(safe) + 8 : CGRectGetMaxX(_stats.frame) + 6, top, leftSize.width,
      leftSize.height);
  _rightBodies.frame =
      CGRectMake(toolbarRight - rightSize.width, top + 48, rightSize.width, rightSize.height);
  // The layout editor needs to see the buttons.
  _leftBodies.alpha = _rightBodies.alpha = _editingLayout ? 0 : 1;
  _shaderBanner.frame = CGRectMake(CGRectGetMidX(safe) - 100, top, 200, 26);
  _transparencySlider.frame = CGRectMake(112, 0, std::max<CGFloat>(0, panelWidth - 126), 44);

  const touch::Layout layout = touch::DefaultLayout(
      {CGRectGetMinX(safe), CGRectGetMinY(safe), CGRectGetWidth(safe), CGRectGetHeight(safe)});
  _move.frame = ToCGRect(layout.move);
  _aim.frame = ToCGRect(layout.look);
  const struct {
    NSInteger action;
    touch::Rect rect;
  } places[] = {
      {SDL_GAMEPAD_BUTTON_SOUTH, layout.a},
      {SDL_GAMEPAD_BUTTON_EAST, layout.b},
      {SDL_GAMEPAD_BUTTON_WEST, layout.x},
      {SDL_GAMEPAD_BUTTON_NORTH, layout.y},
      {SDL_GAMEPAD_BUTTON_DPAD_UP, layout.up},
      {SDL_GAMEPAD_BUTTON_DPAD_DOWN, layout.down},
      {SDL_GAMEPAD_BUTTON_DPAD_LEFT, layout.left},
      {SDL_GAMEPAD_BUTTON_DPAD_RIGHT, layout.right},
      {SDL_GAMEPAD_BUTTON_LEFT_SHOULDER, layout.lb},
      {SDL_GAMEPAD_BUTTON_RIGHT_SHOULDER, layout.rb},
      {kLeftTrigger, layout.lt},
      {kRightTrigger, layout.rt},
      {SDL_GAMEPAD_BUTTON_LEFT_STICK, layout.l3},
      {SDL_GAMEPAD_BUTTON_RIGHT_STICK, layout.r3},
      {SDL_GAMEPAD_BUTTON_BACK, layout.view},
      {SDL_GAMEPAD_BUTTON_START, layout.menu},
  };
  for (const auto& place : places) {
    UIButton* button = _buttons[@(place.action)];
    button.frame = ToCGRect(place.rect);
    button.layer.cornerRadius = place.rect.height / 2;
  }

  const CGRect area = [self controlLayoutArea];
  if (CGRectIsEmpty(area)) {
    return;
  }
  for (UIView* control in _controls.subviews) {
    NSArray<NSNumber*>* position = _savedPositions[[self layoutKey:control]];
    if (position.count != 2) {
      continue;
    }
    const auto x = position[0].doubleValue;
    const auto y = position[1].doubleValue;
    if (std::isfinite(x) && std::isfinite(y)) {
      const CGPoint center = CGPointMake(CGRectGetMinX(area) + x * CGRectGetWidth(area),
                                         CGRectGetMinY(area) + y * CGRectGetHeight(area));
      control.center = KeepControlInside(center, control.bounds.size, area);
    }
  }
}

- (CGRect)controlLayoutArea {
  return UIEdgeInsetsInsetRect(self.bounds,
      UIEdgeInsets{self.safeAreaInsets.top + 56, self.safeAreaInsets.left + 8,
                   self.safeAreaInsets.bottom + 8, self.safeAreaInsets.right + 8});
}

- (NSString*)layoutKey:(UIView*)control {
  return [NSString stringWithFormat:@"%ld", static_cast<long>(control.tag)];
}

- (void)setEditingLayout:(BOOL)editing {
  [self clearControls];
  SDL_UpdateJoysticks();
  _editingLayout = editing;
  _move.editingLayout = editing;
  _aim.editingLayout = editing;
  _layoutDrag.enabled = editing;
  _draggedControl = nil;
  for (UIView* control in _controls.subviews) {
    control.layer.borderWidth = editing ? 2 : 1;
  }
  [_layoutButton setTitle:editing ? @"เสร็จ" : @"แก้ไข" forState:UIControlStateNormal];
  _resetButton.hidden = !editing;
  _transparencyPanel.hidden = !editing;
  _displayMode.hidden = editing;
  _settingsButton.hidden = editing;
  [self setNeedsLayout];
}

- (void)toggleLayoutEditor {
  [self setEditingLayout:!_editingLayout];
}

- (void)resetLayout {
  [_savedPositions removeAllObjects];
  [NSUserDefaults.standardUserDefaults removeObjectForKey:kTouchLayoutPreference];
  [NSUserDefaults.standardUserDefaults removeObjectForKey:kTouchTransparencyPreference];
  [self showTransparency:0];
  [self setNeedsLayout];
}

- (void)dragControl:(UIPanGestureRecognizer*)drag {
  if (!_editingLayout) {
    return;
  }
  const CGRect area = [self controlLayoutArea];
  if (CGRectIsEmpty(area)) {
    return;
  }
  const auto state = drag.state;
  if (state == UIGestureRecognizerStateCancelled) {
    _draggedControl = nil;
    [self setNeedsLayout];
    return;
  }
  const CGPoint movement = [drag translationInView:_controls];
  if (state == UIGestureRecognizerStateBegan) {
    const CGPoint current = [drag locationInView:_controls];
    const CGPoint start = CGPointMake(current.x - movement.x, current.y - movement.y);
    for (UIView* control in _controls.subviews.reverseObjectEnumerator) {
      if (CGRectContainsPoint(control.frame, start)) {
        _draggedControl = control;
        [_controls bringSubviewToFront:control];
        break;
      }
    }
  }
  UIView* control = _draggedControl;
  if (!control) {
    return;
  }
  const CGPoint position = CGPointMake(control.center.x + movement.x, control.center.y + movement.y);
  control.center = KeepControlInside(position, control.bounds.size, area);
  [drag setTranslation:CGPointZero inView:_controls];
  if (state == UIGestureRecognizerStateEnded) {
    const double x = (control.center.x - CGRectGetMinX(area)) / CGRectGetWidth(area);
    const double y = (control.center.y - CGRectGetMinY(area)) / CGRectGetHeight(area);
    _savedPositions[[self layoutKey:control]] = @[@(x), @(y)];
    [NSUserDefaults.standardUserDefaults setObject:_savedPositions forKey:kTouchLayoutPreference];
    _draggedControl = nil;
  }
}

- (void)setGameOnTV:(BOOL)onTV {
  _onTV.hidden = !onTV;
  // Has the renderer look at the picture's shape again.
  NSUserDefaults* preferences = NSUserDefaults.standardUserDefaults;
  [self setFillDisplay:![preferences objectForKey:kFillDisplayPreference] ||
                       [preferences boolForKey:kFillDisplayPreference]];
}

- (BOOL)setFillDisplay:(BOOL)fill {
  if (const auto setFill = MetalFunction<bool (*)(bool)>("RexMetalSetFillDisplay")) {
    return setFill(fill);
  }
  auto& settings = rex::GetSettingsRegistry();
  if (!settings.SetText(kLetterboxSetting, fill ? "false" : "true")) {
    return NO;
  }
  const auto setting = settings.Find(kLetterboxSetting);
  return setting && (*setting)->GetText() == (fill ? "false" : "true");
}

// Shown while the renderer rebuilds the recorded shaders and pipelines before the game's first
// draw (the first launch compiles them all; later launches load most from the device's archive).
- (BOOL)updatePrebuildScreen:(Clock::time_point)now {
  const auto progress = MetalFunction<bool (*)(uint64_t*, uint64_t*)>("RexMetalShaderPrebuildProgress");
  uint64_t done = 0, total = 0;
  if (!progress || !progress(&done, &total)) {
    _prebuildScreen.hidden = YES;
    return NO;
  }
  if (_prebuildScreen.hidden) {
    _prebuildStart = now;
    _prebuildScreen.hidden = NO;
    [self bringSubviewToFront:_prebuildScreen];
  }
  const double seconds = std::chrono::duration<double>(now - _prebuildStart).count();
  _prebuildBar.progress = total ? float(double(done) / double(total)) : 0;
  _prebuildDetail.text =
      total ? [NSString stringWithFormat:@"%llu จาก %llu · %.0f วินาที\nนานเฉพาะการเปิดครั้งแรก",
                                         done, total, seconds]
            : [NSString stringWithFormat:@"กำลังอ่านคลังเชเดอร์ · %.0f วินาที", seconds];
  return YES;
}

// Shown while the renderer compiles shaders, and a moment longer so that it does not flicker
// between bursts.
- (void)updateShaderBanner:(Clock::time_point)now {
  const auto backlog = MetalFunction<uint64_t (*)()>("RexMetalShaderBacklog");
  const uint64_t waiting = backlog ? backlog() : 0;
  if (waiting) {
    _lastShaderWork = now;
    _shaderBanner.text = [NSString stringWithFormat:@"กำลังสร้างเชเดอร์ · %llu", waiting];
    _shaderBanner.hidden = NO;
  } else if (!_shaderBanner.hidden && now - _lastShaderWork > 700ms) {
    _shaderBanner.hidden = YES;
  }
}

- (void)updateDisplayMode {
  if (const auto getFill = MetalFunction<bool (*)()>("RexMetalGetFillDisplay")) {
    _displayMode.enabled = YES;
    _displayMode.selectedSegmentIndex = getFill() ? 1 : 0;
    return;
  }
  const auto setting = rex::GetSettingsRegistry().Find(kLetterboxSetting);
  _displayMode.enabled = setting.has_value();
  _displayMode.selectedSegmentIndex = setting && (*setting)->GetText() == "false" ? 1 : 0;
}

- (void)changeDisplayMode:(UISegmentedControl*)control {
  const BOOL fill = control.selectedSegmentIndex == 1;
  if ([self setFillDisplay:fill]) {
    [NSUserDefaults.standardUserDefaults setBool:fill forKey:kFillDisplayPreference];
  }
  [self updateDisplayMode];
}

- (void)moveStick:(int)axis to:(CGPoint)value {
  if (!_stick) {
    return;
  }
  SDL_SetJoystickVirtualAxis(_stick, axis, static_cast<Sint16>(value.x * SDL_JOYSTICK_AXIS_MAX));
  SDL_SetJoystickVirtualAxis(_stick, axis + 1, static_cast<Sint16>(value.y * SDL_JOYSTICK_AXIS_MAX));
}

- (void)setStickRunning:(BOOL)running {
  _stickRunning = running;
  [self updateLeftTrigger];
}

// LT is held by its own button, by the run gesture, or by both.
- (void)updateLeftTrigger {
  if (_stick) {
    SDL_SetJoystickVirtualAxis(_stick, SDL_GAMEPAD_AXIS_LEFT_TRIGGER,
        _leftTriggerPressed || _stickRunning ? SDL_JOYSTICK_AXIS_MAX : SDL_JOYSTICK_AXIS_MIN);
  }
}

- (void)setAction:(NSInteger)action pressed:(BOOL)pressed {
  if (action == kLeftTrigger) {
    _leftTriggerPressed = pressed;
    [self updateLeftTrigger];
    return;
  }
  if (!_stick) {
    return;
  }
  if (action == kRightTrigger) {
    SDL_SetJoystickVirtualAxis(_stick, SDL_GAMEPAD_AXIS_RIGHT_TRIGGER,
        pressed ? SDL_JOYSTICK_AXIS_MAX : SDL_JOYSTICK_AXIS_MIN);
  } else {
    SDL_SetJoystickVirtualButton(_stick, static_cast<int>(action), pressed);
  }
}

- (void)pressed:(UIButton*)button {
  if (_editingLayout) {
    return;
  }
  button.backgroundColor = [UIColor colorWithWhite:0.44 alpha:0.72];
  [self setAction:button.tag pressed:YES];
}

- (void)released:(UIButton*)button {
  button.backgroundColor = [UIColor colorWithWhite:0.06 alpha:0.42];
  [self setAction:button.tag pressed:NO];
}

- (void)clearControls {
  [_move reset];
  [_aim reset];
  for (UIButton* button in _buttons.allValues) {
    [self released:button];
  }
}

- (void)connectTouchGamepad {
  SDL_VirtualJoystickDesc description;
  SDL_INIT_INTERFACE(&description);
  description.type = SDL_JOYSTICK_TYPE_GAMEPAD;
  description.naxes = SDL_GAMEPAD_AXIS_COUNT;
  description.nbuttons = SDL_GAMEPAD_BUTTON_COUNT;
  description.name = "WWE 2K17 Touch Gamepad";
  _virtualID = SDL_AttachVirtualJoystick(&description);
  if (_virtualID) {
    _stick = SDL_OpenJoystick(_virtualID);
  }
  if (!_stick) {
    NSLog(@"Could not open the touch gamepad: %s", SDL_GetError());
    [self disconnectTouchGamepad];
    return;
  }
  [self clearControls];
  SDL_UpdateJoysticks();
  NSLog(@"WWE 2K17 touch gamepad connected");
}

- (void)disconnectTouchGamepad {
  [self clearControls];
  if (_stick) {
    SDL_CloseJoystick(_stick);
    _stick = nullptr;
  }
  if (_virtualID) {
    SDL_DetachVirtualJoystick(_virtualID);
    _virtualID = 0;
  }
}

- (void)updateTouchGamepad {
  int count = 0;
  SDL_JoystickID* gamepads = SDL_GetGamepads(&count);
  if (!gamepads) {
    _controls.hidden = !_stick || _settingsPanel != nil;
    _layoutButton.hidden = !_stick;
    return;
  }
  bool physical = false;
  for (int i = 0; i < count; ++i) {
    if (!SDL_IsJoystickVirtual(gamepads[i])) {
      physical = true;
      break;
    }
  }
  SDL_free(gamepads);
  if (physical && _stick) {
    if (_editingLayout) {
      [self setEditingLayout:NO];
    }
    [self disconnectTouchGamepad];
  } else if (!physical && !_stick) {
    [self connectTouchGamepad];
  }
  _layoutButton.hidden = physical || !_stick;
  _controls.hidden = _layoutButton.hidden || _settingsPanel != nil;
}

- (void)refresh {
  const auto now = Clock::now();
  if (now - _lastGamepadCheck >= 100ms) {
    [self updateTouchGamepad];
    const BOOL leftChanged = [_leftBodies refresh];
    if ([_rightBodies refresh] || leftChanged) {
      [self setNeedsLayout];
    }
    if ([self updatePrebuildScreen:now]) {
      _shaderBanner.hidden = YES;
    } else {
      [self updateShaderBanner:now];
    }
    _lastGamepadCheck = now;
  }
  if (now - _lastSample < 500ms) {
    return;
  }
  const double fps = _graphics->GetFrameStats().fps;
  SavePowerWhenHot(fps);
  [_stats updateWithFPS:fps];
  _lastSample = now;
}

- (void)disconnect {
  [[NSNotificationCenter defaultCenter] removeObserver:self];
  [self disconnectTouchGamepad];
  [self removeFromSuperview];
}
@end
