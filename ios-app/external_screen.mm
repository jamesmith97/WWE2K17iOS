#import "external_screen.h"

#import <QuartzCore/CAMetalLayer.h>

#include <algorithm>
#include <cmath>

#include <objc/message.h>
#include <objc/runtime.h>

#import "app_log.h"
#import "metal_functions.h"

namespace {

NSNotificationName const kTVChanged = @"WWE2K17TVChanged";

// The TV's own view for the game, while there is a TV.
__weak UIView* g_tv_view = nil;

BOOL IsTV(UISceneSession* session) {
  return [session.role isEqualToString:UIWindowSceneSessionRoleExternalDisplayNonInteractive];
}

}  // namespace

// The TV's window: black, with a line of text until the game is there.
@interface TVController : UIViewController
@end

@implementation TVController {
  CGSize _size;
}

- (void)viewDidLoad {
  [super viewDidLoad];
  self.view.backgroundColor = UIColor.blackColor;
  UILabel* text = [UILabel new];
  text.text = @"WWE 2K17\nเริ่มเกมจากเครื่องของคุณ";
  text.numberOfLines = 2;
  text.textAlignment = NSTextAlignmentCenter;
  text.textColor = [UIColor colorWithWhite:0.8 alpha:1];
  text.font = [UIFont systemFontOfSize:40 weight:UIFontWeightSemibold];
  text.frame = self.view.bounds;
  text.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  [self.view addSubview:text];
}

- (void)viewDidLayoutSubviews {
  [super viewDidLayoutSubviews];
  if (!CGSizeEqualToSize(_size, self.view.bounds.size)) {
    _size = self.view.bounds.size;
    [NSNotificationCenter.defaultCenter postNotificationName:kTVChanged object:nil];
  }
}
@end

@interface TVSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property(nonatomic, strong) UIWindow* window;
@end

@implementation TVSceneDelegate

- (void)scene:(UIScene*)scene
    willConnectToSession:(UISceneSession*)session
                 options:(UISceneConnectionOptions*)options {
  if (![scene isKindOfClass:UIWindowScene.class]) {
    return;
  }
  UIWindowScene* windowScene = (UIWindowScene*)scene;
  const CGSize pixels = windowScene.screen.nativeBounds.size;
  AppLog(@"TV: connected, %.0fx%.0f pixels, up to %ld Hz", pixels.width, pixels.height,
         long(windowScene.screen.maximumFramesPerSecond));
  self.window = [[UIWindow alloc] initWithWindowScene:windowScene];
  self.window.rootViewController = [TVController new];
  self.window.hidden = NO;
  g_tv_view = self.window.rootViewController.view;
  [NSNotificationCenter.defaultCenter postNotificationName:kTVChanged object:nil];
}

- (void)sceneDidDisconnect:(UIScene*)scene {
  AppLog(@"TV: disconnected");
  // The game moves back at once, before the window and all in it goes away.
  g_tv_view = nil;
  [NSNotificationCenter.defaultCenter postNotificationName:kTVChanged object:nil];
  self.window.hidden = YES;
  self.window = nil;
}
@end

namespace {

UISceneConfiguration* TVConfiguration() {
  UISceneConfiguration* configuration =
      [[UISceneConfiguration alloc] initWithName:nil
                                     sessionRole:UIWindowSceneSessionRoleExternalDisplayNonInteractive];
  configuration.delegateClass = TVSceneDelegate.class;
  return configuration;
}

using Configure = UISceneConfiguration* (*)(id, SEL, UIApplication*, UISceneSession*,
                                            UISceneConnectionOptions*);
using Connect = void (*)(id, SEL, UIScene*, UISceneSession*, UISceneConnectionOptions*);
Configure g_sdl_configure = nullptr;
Connect g_sdl_connect = nullptr;

UISceneConfiguration* ConfigureScene(id self, SEL command, UIApplication* app,
                                     UISceneSession* session, UISceneConnectionOptions* options) {
  return IsTV(session) ? TVConfiguration() : g_sdl_configure(self, command, app, session, options);
}

void ConnectScene(id self, SEL command, UIScene* scene, UISceneSession* session,
                  UISceneConnectionOptions* options) {
  if (!IsTV(session)) {
    g_sdl_connect(self, command, scene, session, options);
    return;
  }
  // A scene holds its delegate weakly.
  static TVSceneDelegate* delegate = nil;
  delegate = [TVSceneDelegate new];
  scene.delegate = delegate;
  [delegate scene:scene willConnectToSession:session options:options];
}

// SDL runs the game when any scene connects. A TV's scene (iOS 26 makes one by itself) must not run
// it a second time.
__attribute__((constructor)) void KeepTVFromSDL() {
  Class sdl = NSClassFromString(@"SDLUIKitSceneDelegate");
  if (Method configure = class_getInstanceMethod(
          sdl, @selector(application:configurationForConnectingSceneSession:options:))) {
    g_sdl_configure = reinterpret_cast<Configure>(
        method_setImplementation(configure, reinterpret_cast<IMP>(&ConfigureScene)));
  }
  if (Method connect =
          class_getInstanceMethod(sdl, @selector(scene:willConnectToSession:options:))) {
    g_sdl_connect = reinterpret_cast<Connect>(
        method_setImplementation(connect, reinterpret_cast<IMP>(&ConnectScene)));
  }
}

// iOS 27 gives an app a TV's scene only when it asks. The app is built with the iOS 26 SDK, which
// does not have these names, so they are looked up.
id AskForTV(UIViewController* controller) {
  Class accessoryClass = NSClassFromString(@"UISceneAccessory");
  const SEL make = NSSelectorFromString(@"externalNonInteractiveSceneAccessoryWithConfiguration:");
  const SEL ask = NSSelectorFromString(@"registerSceneAccessory:");
  const SEL enable = NSSelectorFromString(@"setEnabled:");
  if (!accessoryClass) {
    return nil;
  }
  if (!controller || ![accessoryClass respondsToSelector:make] ||
      ![controller respondsToSelector:ask]) {
    AppLog(@"TV: this iOS does not offer the screen as expected");
    return nil;
  }
  using Call = id (*)(id, SEL, id);
  const id accessory = reinterpret_cast<Call>(objc_msgSend)(accessoryClass, make, TVConfiguration());
  const id registration =
      accessory ? reinterpret_cast<Call>(objc_msgSend)(controller, ask, accessory) : nil;
  if ([registration respondsToSelector:enable]) {
    reinterpret_cast<void (*)(id, SEL, BOOL)>(objc_msgSend)(registration, enable, YES);
  }
  AppLog(@"TV: %s", registration ? "asked iOS for the screen" : "iOS refused the request");
  return registration;
}

}  // namespace

@implementation ExternalScreen {
  UIView* _picture;
  UIView* _home;
  UIWindow* _window;
  id _registration;
  BOOL _onTV;
  void (^_changed)(BOOL);
}

- (instancetype)initWithPicture:(UIView*)picture
                         window:(UIWindow*)window
                        changed:(void (^)(BOOL))changed {
  if (self = [super init]) {
    _picture = picture;
    _home = picture.superview;
    _window = window;
    _changed = [changed copy];
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(place)
                                               name:kTVChanged
                                             object:nil];
    _registration = AskForTV(window.rootViewController);
    [self place];
  }
  return self;
}

- (void)stop {
  [NSNotificationCenter.defaultCenter removeObserver:self];
  g_tv_view = nil;
  [self place];
}

- (void)place {
  UIView* tv = g_tv_view;
  // An iPad can have the app's own window on the other screen already.
  if (!_home || (tv && tv.window.windowScene.screen == _window.windowScene.screen)) {
    tv = nil;
  }
  const BOOL onTV = tv != nil;
  if (!onTV && !_onTV) {
    return;
  }
  UIView* place = onTV ? tv : _home;
  CGRect frame = place.bounds;
  if (onTV) {
    // The game's own shape, as large as the TV allows.
    if (CGRectIsEmpty(frame)) {
      return;
    }
    const CGFloat width = std::min(frame.size.width, frame.size.height * 16 / 9);
    const CGFloat height = width * 9 / 16;
    frame = CGRectMake(std::floor((frame.size.width - width) / 2),
                       std::floor((frame.size.height - height) / 2), width, height);
  }
  CAMetalLayer* layer =
      [_picture.layer isKindOfClass:CAMetalLayer.class] ? (CAMetalLayer*)_picture.layer : nil;
  const CGSize drawable = layer.drawableSize;
  const CGFloat scale = layer.contentsScale;
  if (_picture.superview != place) {
    if (onTV) {
      [place addSubview:_picture];
    } else {
      [place insertSubview:_picture atIndex:0];
    }
  }
  _picture.frame = frame;
  [_picture layoutIfNeeded];
  // SDL's view sizes the picture after itself when it is laid out; the renderer has its own size.
  if (layer && drawable.width > 0) {
    layer.contentsScale = scale;
    layer.drawableSize = drawable;
  }
  const BOOL moved = onTV != _onTV;
  _onTV = onTV;
  if (moved) {
    AppLog(@"TV: the game is on %s", onTV ? "the TV" : "this device");
  }
  _changed(onTV);
}
@end
