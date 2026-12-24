#import "launcher.h"

#import <CommonCrypto/CommonDigest.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#include <algorithm>
#include <filesystem>
#include <fstream>
#include <string>
#include <system_error>
#include <vector>

#include "app_log.h"
#include "disc_check.h"
#include "game_settings.h"
#include "shader_store_seed.h"

namespace {

// The name an imported disc image gets in the app's own folder.
NSString* const kDiscName = @"WWE 2K17.iso";
NSString* const kNoteName = @"วางไฟล์ ISO ไว้ที่นี่.txt";

enum class DiscState { kChecking, kImporting, kMissing, kUnreadable, kNotDisc, kWrongDisc, kReady };

UIColor* Color(uint32_t rgb, CGFloat alpha = 1) {
  return [UIColor colorWithRed:(rgb >> 16 & 255) / 255.0 green:(rgb >> 8 & 255) / 255.0
                          blue:(rgb & 255) / 255.0 alpha:alpha];
}

// Kanit, shipped with the app, or the system's font if it is missing.
UIFont* Font(CGFloat size, BOOL bold) {
  return [UIFont fontWithName:bold ? @"Kanit-SemiBold" : @"Kanit-Regular" size:size]
      ?: [UIFont systemFontOfSize:size weight:bold ? UIFontWeightSemibold : UIFontWeightRegular];
}

UILabel* Label(CGFloat size, BOOL bold, UIColor* color) {
  UILabel* label = [UILabel new];
  label.font = Font(size, bold);
  label.textColor = color;
  label.adjustsFontSizeToFitWidth = YES;
  label.minimumScaleFactor = 0.7;
  return label;
}

std::string ExecutableHash(std::istream& image, const disc::Extent& executable) {
  CC_SHA256_CTX context;
  CC_SHA256_Init(&context);
  std::vector<char> buffer(1 << 20);
  for (uint32_t done = 0; done < executable.length;) {
    const uint32_t size = std::min<uint32_t>(executable.length - done, uint32_t(buffer.size()));
    if (!disc::ReadAt(image, executable.offset + done, buffer.data(), size)) {
      return {};
    }
    CC_SHA256_Update(&context, buffer.data(), size);
    done += size;
  }
  unsigned char digest[CC_SHA256_DIGEST_LENGTH];
  CC_SHA256_Final(digest, &context);
  std::string text;
  for (const unsigned char byte : digest) {
    constexpr char kDigits[] = "0123456789abcdef";
    text += kDigits[byte >> 4];
    text += kDigits[byte & 15];
  }
  return text;
}

DiscState CheckDisc(NSURL* url) {
  std::ifstream image(url.fileSystemRepresentation, std::ios::binary);
  if (!image) {
    return DiscState::kUnreadable;
  }
  const auto executable = disc::FindExecutable(image);
  if (!executable) {
    return DiscState::kNotDisc;
  }
  const std::string hash = ExecutableHash(image, *executable);
  if (hash.empty()) {
    return DiscState::kUnreadable;
  }
  return hash == disc::kSupportedExecutable ? DiscState::kReady : DiscState::kWrongDisc;
}

NSURL* Documents() {
  return [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory
                                              inDomains:NSUserDomainMask].firstObject;
}

// The disc images in the app's own folder.
NSArray<NSURL*>* KnownDiscs() {
  NSMutableArray<NSURL*>* discs = [NSMutableArray array];
  NSArray<NSURL*>* files = [NSFileManager.defaultManager
        contentsOfDirectoryAtURL:Documents()
      includingPropertiesForKeys:nil
                         options:NSDirectoryEnumerationSkipsHiddenFiles
                           error:nil];
  for (NSURL* file in files) {
    if ([file.pathExtension.lowercaseString isEqualToString:@"iso"]) {
      [discs addObject:file];
    }
  }
  return discs;
}

// Files lists an app's folder only once there is something in it.
void LeaveNote() {
  NSURL* note = [Documents() URLByAppendingPathComponent:kNoteName];
  [@"ย้ายไฟล์ ISO ของ WWE 2K17 มาไว้ในโฟลเดอร์นี้ แล้วเปิดแอปอีกครั้ง"
      writeToURL:note atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

// Moves the picker's copy into the app's own folder, in place of an earlier one. Nil if it failed.
NSURL* KeepDisc(NSURL* copy) {
  NSURL* kept = [Documents() URLByAppendingPathComponent:kDiscName];
  NSFileManager* files = NSFileManager.defaultManager;
  [files removeItemAtURL:kept error:nil];
  NSError* error = nil;
  if (![files moveItemAtURL:copy toURL:kept error:&error]) {
    AppLog(@"moving the disc image failed: %@", error);
    return nil;
  }
  // It is the player's own file, several GB large: no use in a backup of the phone.
  [kept setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
  return kept;
}

NSString* DiscSummary(NSURL* url) {
  NSNumber* size = nil;
  [url getResourceValue:&size forKey:NSURLFileSizeKey error:nil];
  if (!size) {
    return url.lastPathComponent;
  }
  return [NSString stringWithFormat:@"%@ · %@", url.lastPathComponent,
      [NSByteCountFormatter stringFromByteCount:size.longLongValue
                                     countStyle:NSByteCountFormatterCountStyleFile]];
}

size_t RecordedShaders() {
  size_t most = 0;
  std::error_code ec;
  for (const auto& folder : {shader_store::StoreFolder(), shader_store::BundledStoreFolder()}) {
    for (const auto& file : std::filesystem::directory_iterator(folder, ec)) {
      if (file.path().extension() == ".xsh") {
        most = std::max(most, shader_store::Entries(shader_store::ReadFile(file.path()), true).size());
      }
    }
  }
  return most;
}

// The runtime's log of the last run, or nil.
NSURL* LatestLog() {
  NSArray<NSURL*>* files = [NSFileManager.defaultManager
        contentsOfDirectoryAtURL:[Documents() URLByAppendingPathComponent:@"logs"]
      includingPropertiesForKeys:@[NSURLContentModificationDateKey]
                         options:NSDirectoryEnumerationSkipsHiddenFiles
                           error:nil];
  NSURL* latest = nil;
  NSDate* latestDate = nil;
  for (NSURL* file in files) {
    if ([file.lastPathComponent isEqualToString:AppLogFile().lastPathComponent]) {
      continue;
    }
    NSDate* date = nil;
    [file getResourceValue:&date forKey:NSURLContentModificationDateKey error:nil];
    if (date && (!latestDate || [date compare:latestDate] == NSOrderedDescending)) {
      latest = file;
      latestDate = date;
    }
  }
  return latest;
}

}  // namespace

// A rounded button filled with a vertical gradient.
@interface LauncherButton : UIButton
- (instancetype)initWithColors:(NSArray*)colors border:(UIColor*)border font:(UIFont*)font;
@end

@implementation LauncherButton {
  NSArray* _colors;
}

- (instancetype)initWithColors:(NSArray*)colors border:(UIColor*)border font:(UIFont*)font {
  if (self = [super initWithFrame:CGRectZero]) {
    _colors = colors;
    self.titleLabel.font = font;
    self.titleLabel.adjustsFontSizeToFitWidth = YES;
    [self setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    [self setTitleColor:Color(0xFFFFFF, 0.6) forState:UIControlStateDisabled];
    CAGradientLayer* fill = (CAGradientLayer*)self.layer;
    fill.colors = colors;
    fill.cornerRadius = 5;
    fill.borderWidth = 1;
    fill.borderColor = border.CGColor;
  }
  return self;
}

+ (Class)layerClass {
  return CAGradientLayer.class;
}

- (void)setHighlighted:(BOOL)highlighted {
  [super setHighlighted:highlighted];
  self.alpha = highlighted ? 0.7 : 1;
}

- (void)setEnabled:(BOOL)enabled {
  [super setEnabled:enabled];
  ((CAGradientLayer*)self.layer).colors =
      enabled ? _colors : @[(id)Color(0x4A2026).CGColor, (id)Color(0x2C1216).CGColor];
}

@end

@interface LauncherController : UIViewController <UIDocumentPickerDelegate>
@property(nonatomic, readonly) BOOL finished;
@property(nonatomic, readonly) NSURL* disc;
- (void)showFailure;
@end

@implementation LauncherController {
  UIImageView* _arena;
  UIImageView* _statusIcon;
  UILabel* _status;
  UILabel* _detail;
  UILabel* _shaders;
  LauncherButton* _primary;
  LauncherButton* _change;
  LauncherButton* _settings;
  UIButton* _log;
  UIView* _settingsPanel;
  DiscState _state;
  BOOL _failed;
  // Counts checks, so that one overtaken by a newer choice is ignored.
  NSUInteger _check;
}

- (void)viewDidLoad {
  [super viewDidLoad];
  self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
  self.view.backgroundColor = Color(0x050203);
  self.view.clipsToBounds = YES;
  _arena = [[UIImageView alloc] initWithImage:[UIImage imageNamed:@"launcher-arena.jpg"]];
  [self.view addSubview:_arena];

  UIImageView* title = [[UIImageView alloc] initWithImage:[UIImage imageNamed:@"launcher-title.png"]];
  title.contentMode = UIViewContentModeScaleAspectFit;
  title.isAccessibilityElement = YES;
  title.accessibilityLabel = @"WWE 2K17";
  title.accessibilityTraits |= UIAccessibilityTraitHeader;

  _statusIcon = [UIImageView new];
  _statusIcon.contentMode = UIViewContentModeScaleAspectFit;
  _status = Label(16, YES, UIColor.whiteColor);
  _detail = Label(12.5, NO, Color(0xC9C4C2));
  UIStackView* texts = [[UIStackView alloc] initWithArrangedSubviews:@[_status, _detail]];
  texts.axis = UILayoutConstraintAxisVertical;
  UIStackView* card = [[UIStackView alloc] initWithArrangedSubviews:@[_statusIcon, texts]];
  card.spacing = 12;
  card.alignment = UIStackViewAlignmentCenter;

  _primary = [[LauncherButton alloc]
      initWithColors:@[(id)Color(0xD3122A).CGColor, (id)Color(0x8F0719).CGColor]
              border:Color(0xFF7A7A, 0.35)
                font:Font(24, YES)];
  [_primary addTarget:self action:@selector(primaryTapped) forControlEvents:UIControlEventTouchUpInside];
  NSArray* quiet = @[(id)Color(0x1D1A22, 0.85).CGColor, (id)Color(0x131117, 0.85).CGColor];
  UIColor* outline = Color(0xFFFFFF, 0.18);
  _change = [[LauncherButton alloc] initWithColors:quiet border:outline font:Font(15, NO)];
  [_change setTitle:@"เปลี่ยนไฟล์เกม" forState:UIControlStateNormal];
  [_change addTarget:self action:@selector(pickDisc) forControlEvents:UIControlEventTouchUpInside];
  _settings = [[LauncherButton alloc] initWithColors:quiet border:outline font:Font(15, NO)];
  [_settings setTitle:@"ตั้งค่า" forState:UIControlStateNormal];
  [_settings addTarget:self action:@selector(openSettings) forControlEvents:UIControlEventTouchUpInside];
  UIStackView* secondary = [[UIStackView alloc] initWithArrangedSubviews:@[_change, _settings]];
  secondary.spacing = 10;
  secondary.distribution = UIStackViewDistributionFillEqually;

  _shaders = Label(12, NO, Color(0xB5AFAD));

  UIStackView* column = [[UIStackView alloc]
      initWithArrangedSubviews:@[title, card, _primary, secondary, _shaders]];
  column.translatesAutoresizingMaskIntoConstraints = NO;
  column.axis = UILayoutConstraintAxisVertical;
  column.spacing = 12;
  [self.view addSubview:column];

  // For sending a problem on without a computer.
  _log = [UIButton buttonWithType:UIButtonTypeSystem];
  _log.translatesAutoresizingMaskIntoConstraints = NO;
  _log.tintColor = UIColor.whiteColor;
  [_log setTitle:@"ส่งบันทึกปัญหา" forState:UIControlStateNormal];
  _log.titleLabel.font = Font(14, NO);
  [_log setImage:[UIImage systemImageNamed:@"square.and.arrow.up"] forState:UIControlStateNormal];
  [_log addTarget:self action:@selector(shareLog) forControlEvents:UIControlEventTouchUpInside];
  [self.view addSubview:_log];

  const auto safe = self.view.safeAreaLayoutGuide;
  [NSLayoutConstraint activateConstraints:@[
    [column.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16],
    [column.centerYAnchor constraintEqualToAnchor:safe.centerYAnchor],
    [column.widthAnchor constraintEqualToConstant:330],
    [_statusIcon.widthAnchor constraintEqualToConstant:26],
    [_statusIcon.heightAnchor constraintEqualToConstant:26],
    [title.heightAnchor constraintEqualToAnchor:title.widthAnchor
                                     multiplier:title.image.size.height / std::max<CGFloat>(title.image.size.width, 1)],
    [card.heightAnchor constraintEqualToConstant:48],
    [_primary.heightAnchor constraintEqualToConstant:60],
    [secondary.heightAnchor constraintEqualToConstant:46],
    [_log.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16],
    [_log.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-6],
    [_log.heightAnchor constraintEqualToConstant:44],
  ]];

  [self showShaders];
  [self lookForDisc];
  // The player may have been in Files meanwhile, moving the disc image in.
  [NSNotificationCenter.defaultCenter addObserver:self
                                         selector:@selector(becameActive)
                                             name:UIApplicationDidBecomeActiveNotification
                                           object:nil];
}

- (void)becameActive {
  if (_finished || _failed || _state == DiscState::kReady || _state == DiscState::kChecking ||
      (_state == DiscState::kImporting && KnownDiscs().count == 0)) {
    return;
  }
  [self lookForDisc];
}

- (void)lookForDisc {
  NSArray<NSURL*>* discs = KnownDiscs();
  if (discs.count == 0) {
    LeaveNote();
  }
  [self checkDiscs:discs picked:NO];
}

// The ring stays at the picture's own place from the left, clear of the column of buttons.
- (void)viewDidLayoutSubviews {
  [super viewDidLayoutSubviews];
  const CGSize image = _arena.image.size;
  const CGSize size = self.view.bounds.size;
  if (image.width > 0 && image.height > 0) {
    const CGFloat scale = std::max(size.width / image.width, size.height / image.height);
    _arena.frame = CGRectMake(0, 0, image.width * scale, image.height * scale);
  }
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
  return UIInterfaceOrientationMaskLandscape;
}

- (BOOL)prefersStatusBarHidden {
  return YES;
}

- (BOOL)prefersHomeIndicatorAutoHidden {
  return YES;
}

- (void)showShaders {
  const size_t count = RecordedShaders();
  // The build is there to be read off a screenshot.
  NSString* build = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleVersion"];
  NSString* shaders = count
      ? [NSString stringWithFormat:@"เชเดอร์ที่บันทึกไว้ %@ รายการ",
            [NSNumberFormatter localizedStringFromNumber:@(count) numberStyle:NSNumberFormatterDecimalStyle]]
      : @"ยังไม่มีเชเดอร์ที่บันทึกไว้ ฉากใหม่อาจสะดุดในครั้งแรก";
  _shaders.text = [NSString stringWithFormat:@"%@ · บิลด์ %@", shaders, build];
}

// Tries the discs in order and settles on the first that is right, or on the first one's problem.
- (void)checkDiscs:(NSArray<NSURL*>*)discs picked:(BOOL)picked {
  const NSUInteger check = ++_check;
  if (discs.count == 0) {
    [self showState:DiscState::kMissing disc:nil];
    return;
  }
  [self showState:DiscState::kChecking disc:discs[0]];
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSURL* chosen = discs[0];
    DiscState state = DiscState::kMissing;
    for (NSURL* url in discs) {
      const DiscState found = CheckDisc(url);
      if (url == chosen || found == DiscState::kReady) {
        chosen = url;
        state = found;
      }
      if (found == DiscState::kReady) {
        break;
      }
    }
    if (picked) {
      // Only a disc that works takes the place of one that is there.
      NSURL* kept = state == DiscState::kReady ? KeepDisc(chosen) : nil;
      if (kept) {
        chosen = kept;
      } else {
        [NSFileManager.defaultManager removeItemAtURL:chosen error:nil];
        if (state == DiscState::kReady) {
          state = DiscState::kUnreadable;
        }
      }
    }
    dispatch_async(dispatch_get_main_queue(), ^{
      if (check != self->_check) {
        return;
      }
      [self showState:state disc:chosen];
    });
  });
}

- (void)showState:(DiscState)state disc:(NSURL*)url {
  constexpr const char* kStates[] = {"checking", "importing", "no disc", "cannot be read",
                                     "not a disc", "wrong disc", "ready"};
  AppLog(@"disc: %s, %@", kStates[size_t(state)], url ? DiscSummary(url) : @"no file");
  _state = state;
  _disc = state == DiscState::kReady ? url : nil;
  NSString* symbol = @"exclamationmark.circle.fill";
  UIColor* tint = Color(0xFFD778);
  switch (state) {
    case DiscState::kChecking:
      _status.text = @"กำลังตรวจไฟล์เกม…";
      _detail.text = url.lastPathComponent;
      symbol = @"hourglass.circle.fill";
      break;
    case DiscState::kImporting:
      _status.text = @"กำลังนำเข้าไฟล์เกม…";
      _detail.text = @"ไฟล์ใหญ่อาจใช้เวลาหลายนาที อย่าเพิ่งปิดแอป";
      symbol = @"hourglass.circle.fill";
      break;
    case DiscState::kMissing:
      _status.text = @"ยังไม่มีไฟล์เกม";
      _detail.text = @"เลือกไฟล์ ISO หรือย้ายไปที่ ใน iPhone ของฉัน > WWE 2K17";
      break;
    case DiscState::kUnreadable:
      _status.text = @"เปิดไฟล์เกมไม่ได้";
      _detail.text = @"ไฟล์อาจยังโหลดไม่ครบ หรือพื้นที่ในเครื่องไม่พอ";
      break;
    case DiscState::kNotDisc:
      _status.text = @"ไฟล์นี้ไม่ใช่แผ่นเกม Xbox 360";
      _detail.text = url.lastPathComponent;
      break;
    case DiscState::kWrongDisc:
      _status.text = @"แผ่นนี้ไม่ใช่รุ่นที่รองรับ";
      _detail.text = @"ต้องเป็น WWE 2K17 USA/Europe (Media ID 4F44F525)";
      break;
    case DiscState::kReady:
      _status.text = @"แผ่นเกมถูกต้อง พร้อมเล่น";
      _detail.text = DiscSummary(url);
      symbol = @"checkmark.circle.fill";
      tint = Color(0x37C871);
      break;
  }
  _statusIcon.image = [UIImage systemImageNamed:symbol];
  _statusIcon.tintColor = tint;
  const BOOL ready = state == DiscState::kReady;
  const BOOL checking = state == DiscState::kChecking;
  [_primary setTitle:ready || checking ? @"เข้าสังเวียน" : @"เลือกไฟล์เกม"
            forState:UIControlStateNormal];
  _primary.enabled = !checking;
  // Without a disc the large button is the one that picks.
  _change.hidden = !ready && !checking;
}

- (void)primaryTapped {
  if (_failed) {
    _finished = YES;
  } else if (_state != DiscState::kReady) {
    [self pickDisc];
  } else {
    [_primary setTitle:@"กำลังเข้าเกม…" forState:UIControlStateNormal];
    _primary.enabled = NO;
    self.view.userInteractionEnabled = NO;
    _finished = YES;
  }
}

- (void)pickDisc {
  // As a copy, because an app signed by a sideloading tool is often refused files outside its own
  // folder. On the phone's own storage, iOS makes the copy at once and it takes no more space.
  UIDocumentPickerViewController* picker =
      [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeItem] asCopy:YES];
  picker.delegate = self;
  [self presentViewController:picker animated:YES completion:nil];
  // Seen once the picker closes, until the copy arrives.
  ++_check;
  [self showState:DiscState::kImporting disc:nil];
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController*)picker {
  AppLog(@"disc picker: cancelled");
  [self lookForDisc];
}

- (void)documentPicker:(UIDocumentPickerViewController*)picker
    didPickDocumentsAtURLs:(NSArray<NSURL*>*)urls {
  AppLog(@"disc picker: %lu files", (unsigned long)urls.count);
  if (NSURL* url = urls.firstObject) {
    [self checkDiscs:@[url] picked:YES];
  } else {
    [self lookForDisc];
  }
}

- (void)openSettings {
  if (_settingsPanel) {
    return;
  }
  __weak LauncherController* weakSelf = self;
  _settingsPanel = CreateGameSettingsPanel(
      YES, ![NSUserDefaults.standardUserDefaults boolForKey:kHideStatsPreference],
      ^(BOOL visible) {
        [NSUserDefaults.standardUserDefaults setBool:!visible forKey:kHideStatsPreference];
      },
      ^{ [weakSelf closeSettings]; });
  _settingsPanel.frame = self.view.bounds;
  _settingsPanel.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  [self.view addSubview:_settingsPanel];
}

- (void)closeSettings {
  [_settingsPanel removeFromSuperview];
  _settingsPanel = nil;
}

- (void)shareLog {
  NSMutableArray<NSURL*>* logs = [NSMutableArray arrayWithObject:AppLogFile()];
  if (NSURL* run = LatestLog()) {
    [logs addObject:run];
  }
  UIActivityViewController* sheet =
      [[UIActivityViewController alloc] initWithActivityItems:logs applicationActivities:nil];
  sheet.popoverPresentationController.sourceView = _log;
  sheet.popoverPresentationController.sourceRect = _log.bounds;
  [self presentViewController:sheet animated:YES completion:nil];
}

- (void)showFailure {
  _failed = YES;
  _finished = NO;
  self.view.userInteractionEnabled = YES;
  _status.text = @"เปิดเกมไม่สำเร็จ";
  _detail.text = @"กดส่งบันทึกปัญหามุมขวาล่าง เพื่อให้ช่วยดูสาเหตุ";
  _statusIcon.image = [UIImage systemImageNamed:@"xmark.circle.fill"];
  _statusIcon.tintColor = Color(0xF0283F);
  [_primary setTitle:@"ปิดแอป" forState:UIControlStateNormal];
  _primary.enabled = YES;
  _change.superview.hidden = YES;
}

@end

@implementation Launcher {
  UIWindow* _window;
  LauncherController* _controller;
}

+ (instancetype)launcher {
  for (UIScene* scene in UIApplication.sharedApplication.connectedScenes) {
    if ([scene isKindOfClass:UIWindowScene.class]) {
      return [[Launcher alloc] initWithScene:(UIWindowScene*)scene];
    }
  }
  return nil;
}

- (instancetype)initWithScene:(UIWindowScene*)scene {
  if (self = [super init]) {
    _controller = [LauncherController new];
    _window = [[UIWindow alloc] initWithWindowScene:scene];
    // Above the game's window, which appears while the launcher still says the game is starting.
    _window.windowLevel = UIWindowLevelNormal + 1;
    _window.rootViewController = _controller;
    [_window makeKeyAndVisible];
  }
  return self;
}

// SDL calls main() from inside the app's run loop and expects it to run that loop itself, in both
// of these modes, as SDL does when it pumps events.
- (void)runUntilFinished {
  while (!_controller.finished) {
    @autoreleasepool {
      CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.1, true);
      CFRunLoopRunInMode((__bridge CFRunLoopMode)UITrackingRunLoopMode, 0.002, true);
    }
  }
  // The main thread is busy from here on, so put the last change on screen now.
  [_window layoutIfNeeded];
  [CATransaction flush];
}

- (NSString*)waitForPlay {
  [self runUntilFinished];
  return _controller.disc.path;
}

- (void)dismiss {
  UIWindow* window = _window;
  _window = nil;
  [UIView animateWithDuration:0.3
      animations:^{ window.alpha = 0; }
      completion:^(BOOL) { window.hidden = YES; }];
}

- (void)waitAfterFailure {
  [_controller showFailure];
  [_window makeKeyAndVisible];
  [self runUntilFinished];
}

@end
