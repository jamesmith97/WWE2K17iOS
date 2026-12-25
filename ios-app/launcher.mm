#import "launcher.h"

#import <CommonCrypto/CommonDigest.h>
#import <GameController/GameController.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#include <algorithm>
#include <atomic>
#include <filesystem>
#include <fstream>
#include <memory>
#include <string>
#include <system_error>
#include <vector>

#include "app_log.h"
#include "device_status.h"
#include "disc_check.h"
#include "game_files.h"
#include "game_settings.h"
#include "glass.h"
#include "memory_sheet.h"
#include "report_sheet.h"
#include "reports.h"
#include "shader_store_seed.h"
#include "support_sheet.h"

namespace {

// A picked disc image while it is unpacked. Files does not show the name.
NSString* const kImportName = @".import.iso";
// The unpacked game, in the app's own folder, where the player can put mods.
NSString* const kGameFolder = @"Game";
NSString* const kNoteName = @"วางไฟล์ ISO ไว้ที่นี่.txt";
NSString* const kContact = @"https://www.facebook.com/share/1Er6mhTZPo/?mibextid=wwXIfr";
// Left free on the phone after unpacking.
constexpr uint64_t kSpareStorage = 500'000'000;

enum class GameState {
  kChecking, kImporting, kUnpacking, kVerifying,
  kMissing, kUnreadable, kNotDisc, kWrongDisc, kCutOff, kNoSpace, kIncomplete, kReady,
};

// What a check of the disc or of the unpacked game found.
struct Finding {
  GameState state = GameState::kMissing;
  uint64_t has = 0;
  uint64_t needs = 0;
  size_t files = 0;
  size_t changed = 0;
  std::string example;
};

// Set to stop the work it was given to.
using Stop = std::shared_ptr<std::atomic<bool>>;

UIColor* Color(uint32_t rgb, CGFloat alpha = 1) {
  return [UIColor colorWithRed:(rgb >> 16 & 255) / 255.0 green:(rgb >> 8 & 255) / 255.0
                          blue:(rgb & 255) / 255.0 alpha:alpha];
}

UIColor* Gold() { return Color(0xF2D08A); }

UILabel* Label(CGFloat size, BOOL bold, UIColor* color) {
  UILabel* label = [UILabel new];
  label.font = [UIFont systemFontOfSize:size weight:bold ? UIFontWeightSemibold : UIFontWeightRegular];
  label.textColor = color;
  label.adjustsFontSizeToFitWidth = YES;
  label.minimumScaleFactor = 0.7;
  return label;
}

UIImage* Symbol(NSString* name, CGFloat size, UIColor* color) {
  UIImageSymbolConfiguration* configuration =
      [UIImageSymbolConfiguration configurationWithPointSize:size weight:UIImageSymbolWeightMedium];
  return [[UIImage systemImageNamed:name withConfiguration:configuration]
      imageWithTintColor:color renderingMode:UIImageRenderingModeAlwaysOriginal];
}

void SetTitle(UIButton* button, NSString* title, CGFloat size, UIColor* color) {
  UIButtonConfiguration* configuration = button.configuration;
  configuration.attributedTitle = [[NSAttributedString alloc]
      initWithString:title
          attributes:@{NSFontAttributeName : [UIFont systemFontOfSize:size weight:UIFontWeightSemibold],
                       NSForegroundColorAttributeName : color}];
  configuration.titleLineBreakMode = NSLineBreakByTruncatingTail;
  button.configuration = configuration;
}

// A small glass capsule with one line of text.
UIView* Chip(UILabel* label) {
  UIVisualEffectView* chip = GlassPane(-1, nil);
  label.translatesAutoresizingMaskIntoConstraints = NO;
  [chip.contentView addSubview:label];
  [NSLayoutConstraint activateConstraints:@[
    [chip.heightAnchor constraintEqualToConstant:32],
    [label.leadingAnchor constraintEqualToAnchor:chip.contentView.leadingAnchor constant:12],
    [label.trailingAnchor constraintEqualToAnchor:chip.contentView.trailingAnchor constant:-12],
    [label.centerYAnchor constraintEqualToAnchor:chip.contentView.centerYAnchor],
  ]];
  return chip;
}

CAGradientLayer* Shade(CGPoint from, CGPoint to, NSArray* alphas) {
  CAGradientLayer* shade = [CAGradientLayer layer];
  NSMutableArray* colors = [NSMutableArray array];
  for (NSNumber* alpha in alphas) {
    [colors addObject:(id)Color(0x000000, alpha.doubleValue).CGColor];
  }
  shade.colors = colors;
  shade.startPoint = from;
  shade.endPoint = to;
  return shade;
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

bool IsSupported(std::istream& file, const disc::Extent& executable) {
  return ExecutableHash(file, executable) == disc::kSupportedExecutable;
}

// Whether the image is the right disc, and whole.
Finding CheckDisc(NSURL* url) {
  std::ifstream image(url.fileSystemRepresentation, std::ios::binary);
  std::error_code ec;
  const uint64_t size = std::filesystem::file_size(url.fileSystemRepresentation, ec);
  if (!image || ec) {
    return {GameState::kUnreadable};
  }
  const auto executable = disc::FindExecutable(image);
  const auto contents = disc::List(image);
  if (!executable || !contents) {
    return {GameState::kNotDisc};
  }
  if (executable->offset + executable->length <= size && !IsSupported(image, *executable)) {
    return {GameState::kWrongDisc};
  }
  if (contents->needed > size) {
    return {GameState::kCutOff, size, contents->needed};
  }
  return {GameState::kReady, size, contents->bytes, contents->files.size()};
}

NSURL* Documents() {
  return [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory
                                              inDomains:NSUserDomainMask].firstObject;
}

NSURL* GameFolder() {
  return [Documents() URLByAppendingPathComponent:kGameFolder isDirectory:YES];
}

NSURL* ImportedDisc() { return [Documents() URLByAppendingPathComponent:kImportName]; }

// The list of the game's files, written when they were unpacked.
std::string FileList() {
  NSURL* support = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory
                                                        inDomains:NSUserDomainMask].firstObject;
  [NSFileManager.defaultManager createDirectoryAtURL:support withIntermediateDirectories:YES
                                          attributes:nil error:nil];
  return [support URLByAppendingPathComponent:@"game-files.txt"].fileSystemRepresentation;
}

// The unpacked game: that its files are there, and with `progress` that every byte is the disc's.
// A folder the player unpacked on a computer has no list, so only the program is checked.
Finding CheckGame(const game_files::Progress& progress) {
  const std::filesystem::path folder = GameFolder().fileSystemRepresentation;
  std::error_code ec;
  const std::filesystem::path program = folder / "default.xex";
  const uint64_t size = std::filesystem::file_size(program, ec);
  if (ec) {
    return {std::filesystem::exists(folder) ? GameState::kIncomplete : GameState::kMissing,
            0, 0, 1, 0, "default.xex"};
  }
  std::ifstream file(program, std::ios::binary);
  if (!IsSupported(file, {0, uint32_t(size)})) {
    return {GameState::kWrongDisc};
  }
  const auto records = game_files::ReadList(FileList());
  const auto check = game_files::Compare(folder, records, progress);
  if (!check.missing.empty()) {
    return {GameState::kIncomplete, 0, 0, check.missing.size(), 0, check.missing[0]};
  }
  return {GameState::kReady, 0, 0, records.size(), check.changed.size(),
          check.changed.empty() ? "" : check.changed[0]};
}

// The disc images in the app's own folder: one whose unpacking was interrupted, and the player's.
NSArray<NSURL*>* KnownDiscs() {
  NSMutableArray<NSURL*>* discs = [NSMutableArray array];
  if ([ImportedDisc() checkResourceIsReachableAndReturnError:nil]) {
    [discs addObject:ImportedDisc()];
  }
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

uint64_t FreeStorage() {
  NSNumber* bytes = nil;
  [Documents() getResourceValue:&bytes forKey:NSURLVolumeAvailableCapacityForImportantUsageKey
                          error:nil];
  return bytes.unsignedLongLongValue;
}

// Unpacks a disc that CheckDisc found good. The picker's own copy goes once it has been unpacked.
GameState UnpackDisc(NSURL* url, const game_files::Progress& progress) {
  std::ifstream image(url.fileSystemRepresentation, std::ios::binary);
  const auto contents = disc::List(image);
  if (!contents) {
    return GameState::kUnreadable;
  }
  const auto result = game_files::Unpack(image, *contents, GameFolder().fileSystemRepresentation,
                                         FileList(), progress);
  AppLog(@"unpacking %zu files: result %d", contents->files.size(), int(result));
  if (result == game_files::Unpacking::kReadFailed) {
    return GameState::kUnreadable;
  }
  if (result == game_files::Unpacking::kWriteFailed) {
    return GameState::kNoSpace;
  }
  if (result == game_files::Unpacking::kDone) {
    // The player's own files, several GB: no use in a backup of the phone.
    [GameFolder() setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
    [NSFileManager.defaultManager removeItemAtURL:ImportedDisc() error:nil];
  }
  return GameState::kReady;
}

bool HasSaves() {
  // <player>/<title>/00000001/<save>, somewhere under the app's folder.
  std::error_code ec;
  const std::filesystem::path root = Documents().fileSystemRepresentation;
  using Walk = std::filesystem::recursive_directory_iterator;
  for (Walk it(root, std::filesystem::directory_options::skip_permission_denied, ec), end;
       !ec && it != end; it.increment(ec)) {
    const std::filesystem::path& path = it->path();
    if (path.filename() == GameFolder().lastPathComponent.UTF8String || it.depth() > 6) {
      it.disable_recursion_pending();
    } else if (path.filename() == "00000001" && path.parent_path().filename() == "545408BA" &&
               !std::filesystem::is_empty(path, ec)) {
      return true;
    }
  }
  return false;
}

// Files lists an app's folder only once there is something in it.
void LeaveNote() {
  NSURL* note = [Documents() URLByAppendingPathComponent:kNoteName];
  [@"ย้ายไฟล์ ISO ของ WWE 2K17 มาไว้ในโฟลเดอร์นี้ แล้วเปิดแอปอีกครั้ง"
      writeToURL:note atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

// Moves the picker's copy to where an interrupted unpacking finds it again.
bool KeepDisc(NSURL* copy) {
  NSFileManager* files = NSFileManager.defaultManager;
  [files removeItemAtURL:ImportedDisc() error:nil];
  NSError* error = nil;
  if (![files moveItemAtURL:copy toURL:ImportedDisc() error:&error]) {
    AppLog(@"moving the disc image failed: %@", error);
    return false;
  }
  [ImportedDisc() setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
  return true;
}

NSString* FileSize(uint64_t bytes) {
  return [NSByteCountFormatter stringFromByteCount:(long long)bytes
                                        countStyle:NSByteCountFormatterCountStyleFile];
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

@interface LauncherController : UIViewController <UIDocumentPickerDelegate>
@property(nonatomic, readonly) BOOL finished;
@property(nonatomic, readonly) NSURL* game;
- (void)showFailure;
@end

@implementation LauncherController {
  UIImageView* _arena;
  NSArray<CAGradientLayer*>* _shades;
  UIView* _statusBadge;
  UIImageView* _statusIcon;
  UILabel* _status;
  UILabel* _detail;
  UILabel* _memory;
  UILabel* _shaders;
  UILabel* _program;
  UILabel* _files;
  UILabel* _saves;
  UILabel* _picture;
  UILabel* _controller;
  UIProgressView* _progress;
  UIButton* _primary;
  UIButton* _update;
  UIStackView* _tools;
  UIButton* _report;
  UIView* _settingsPanel;
  GameState _state;
  BOOL _failed;
  NSInteger _newestBuild;
  // The work going on. A newer choice stops it, and its answer is then ignored.
  Stop _stop;
}

// A line on the panel. Returns the label for its value.
- (UILabel*)addRow:(NSString*)name symbol:(NSString*)symbol to:(UIStackView*)rows {
  UIView* line = [UIView new];
  line.backgroundColor = Color(0xFFFFFF, 0.12);
  [line.heightAnchor constraintEqualToConstant:0.5].active = YES;
  [rows addArrangedSubview:line];
  UIImageView* icon = [[UIImageView alloc] initWithImage:Symbol(symbol, 12, Gold())];
  icon.contentMode = UIViewContentModeCenter;
  UILabel* title = Label(13, NO, Color(0xD6D0CC));
  title.text = name;
  UILabel* value = Label(13, YES, UIColor.whiteColor);
  value.textAlignment = NSTextAlignmentRight;
  [title setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
  UIStackView* row = [[UIStackView alloc] initWithArrangedSubviews:@[icon, title, value]];
  row.spacing = 8;
  [icon.widthAnchor constraintEqualToConstant:20].active = YES;
  [row.heightAnchor constraintEqualToConstant:28].active = YES;
  [rows addArrangedSubview:row];
  return value;
}

- (UIButton*)glassButton:(NSString*)title symbol:(NSString*)symbol action:(SEL)action {
  UIButtonConfiguration* configuration = GlassButtonConfiguration(false);
  configuration.image = Symbol(symbol, 16, Gold());
  configuration.imagePlacement = NSDirectionalRectEdgeTop;
  configuration.imagePadding = 4;
  configuration.contentInsets = NSDirectionalEdgeInsetsMake(6, 4, 6, 4);
  configuration.cornerStyle = UIButtonConfigurationCornerStyleFixed;
  configuration.background.cornerRadius = 20;
  UIButton* button = [UIButton buttonWithConfiguration:configuration primaryAction:nil];
  SetTitle(button, title, 11.5, UIColor.whiteColor);
  [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
  return button;
}

- (void)viewDidLoad {
  [super viewDidLoad];
  self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
  self.view.backgroundColor = Color(0x050203);
  self.view.clipsToBounds = YES;
  _arena = [[UIImageView alloc] initWithImage:[UIImage imageNamed:@"launcher-arena.jpg"]];
  [self.view addSubview:_arena];
  // Darker behind the buttons and along the bottom.
  _shades = @[Shade(CGPointMake(0, 0.5), CGPointMake(0.75, 0.5), @[@0.8, @0.4, @0]),
              Shade(CGPointMake(0.5, 1), CGPointMake(0.5, 0.5), @[@0.65, @0])];
  for (CAGradientLayer* shade in _shades) {
    [self.view.layer addSublayer:shade];
  }

  // On the left: the game, and what to do.
  UILabel* build = Label(12, YES, Gold());
  build.text = [NSString stringWithFormat:@"BUILD %ld", long(AppBuild())];
  _memory = Label(12, YES, UIColor.whiteColor);
  UIView* memory = Chip(_memory);
  memory.isAccessibilityElement = YES;
  memory.accessibilityTraits = UIAccessibilityTraitButton;
  [memory addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self
                                                                        action:@selector(showMemory)]];
  UIStackView* chips = [[UIStackView alloc] initWithArrangedSubviews:@[Chip(build), memory, [UIView new]]];
  chips.spacing = 8;
  UIImageView* title = [[UIImageView alloc] initWithImage:[UIImage imageNamed:@"launcher-title.png"]];
  title.contentMode = UIViewContentModeScaleAspectFit;
  title.isAccessibilityElement = YES;
  title.accessibilityLabel = @"WWE 2K17";
  title.accessibilityTraits |= UIAccessibilityTraitHeader;
  UILabel* subtitle = Label(12, NO, Color(0xC9C4C2));
  subtitle.text = @"Xbox 360 · iOS Native Port · ภาษาไทย";

  UIButtonConfiguration* play = GlassButtonConfiguration(true);
  play.baseBackgroundColor = Color(0xB5122A);
  play.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
  play.imagePadding = 10;
  _primary = [UIButton buttonWithConfiguration:play primaryAction:nil];
  [_primary addTarget:self action:@selector(primaryTapped) forControlEvents:UIControlEventTouchUpInside];

  _update = [self glassButton:@"อัปเดต" symbol:@"arrow.down.circle" action:@selector(updateTapped)];
  _report = [self glassButton:@"แจ้งบัค" symbol:@"exclamationmark.bubble" action:@selector(reportTapped)];
  _tools = [[UIStackView alloc] initWithArrangedSubviews:@[
    [self glassButton:@"ตั้งค่า" symbol:@"slider.horizontal.3" action:@selector(openSettings)],
    [self glassButton:@"ไฟล์เกม" symbol:@"folder" action:@selector(openFiles:)],
    _report,
    _update,
  ]];
  _tools.spacing = 8;
  _tools.distribution = UIStackViewDistributionFillEqually;

  UIButtonConfiguration* heart = GlassButtonConfiguration(false);
  heart.image = Symbol(@"heart.fill", 13, Color(0xFF4A60));
  heart.imagePadding = 6;
  heart.contentInsets = NSDirectionalEdgeInsetsMake(6, 14, 6, 14);
  heart.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
  UIButton* support = [UIButton buttonWithConfiguration:heart primaryAction:nil];
  SetTitle(support, @"สนับสนุนผมได้ที่นี่ครับ", 13, UIColor.whiteColor);
  UIButton* contact = [UIButton buttonWithConfiguration:[UIButtonConfiguration plainButtonConfiguration]
                                          primaryAction:nil];
  SetTitle(contact, @"ติดต่อสอบถาม · by JPCPhone", 12.5, Gold());
  [support addTarget:self action:@selector(showSupport) forControlEvents:UIControlEventTouchUpInside];
  [contact addTarget:self action:@selector(openContact) forControlEvents:UIControlEventTouchUpInside];
  UIStackView* credit = [[UIStackView alloc] initWithArrangedSubviews:@[support, contact]];
  credit.spacing = 4;
  credit.distribution = UIStackViewDistributionFillProportionally;

  UIStackView* column = [[UIStackView alloc]
      initWithArrangedSubviews:@[chips, title, subtitle, _primary, _tools, credit]];
  column.translatesAutoresizingMaskIntoConstraints = NO;
  column.axis = UILayoutConstraintAxisVertical;
  column.spacing = 10;
  [column setCustomSpacing:8 afterView:chips];
  [column setCustomSpacing:2 afterView:title];
  [self.view addSubview:column];

  // On the right: how the game's files and the phone are doing.
  UIVisualEffectView* panel = GlassPane(28, Color(0x0B080C, 0.6));
  panel.translatesAutoresizingMaskIntoConstraints = NO;
  [self.view addSubview:panel];
  _statusIcon = [UIImageView new];
  _statusIcon.translatesAutoresizingMaskIntoConstraints = NO;
  _statusIcon.contentMode = UIViewContentModeCenter;
  _statusBadge = [UIView new];
  _statusBadge.layer.cornerRadius = 21;
  [_statusBadge addSubview:_statusIcon];
  _status = Label(16, YES, UIColor.whiteColor);
  _detail = Label(12, NO, Color(0xC9C4C2));
  _detail.numberOfLines = 2;
  UIStackView* texts = [[UIStackView alloc] initWithArrangedSubviews:@[_status, _detail]];
  texts.axis = UILayoutConstraintAxisVertical;
  UIStackView* state = [[UIStackView alloc] initWithArrangedSubviews:@[_statusBadge, texts]];
  state.spacing = 12;
  state.alignment = UIStackViewAlignmentCenter;
  _progress = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
  _progress.progressTintColor = Gold();
  UIStackView* rows = [[UIStackView alloc] initWithArrangedSubviews:@[state, _progress]];
  rows.translatesAutoresizingMaskIntoConstraints = NO;
  rows.axis = UILayoutConstraintAxisVertical;
  [rows setCustomSpacing:4 afterView:state];
  [rows setCustomSpacing:6 afterView:_progress];
  _program = [self addRow:@"default.xex" symbol:@"cpu" to:rows];
  _files = [self addRow:@"ไฟล์เกม" symbol:@"folder" to:rows];
  _saves = [self addRow:@"เซฟเกม" symbol:@"internaldrive" to:rows];
  _picture = [self addRow:@"ความละเอียด" symbol:@"sparkles.tv" to:rows];
  _controller = [self addRow:@"จอย" symbol:@"gamecontroller" to:rows];
  _shaders = [self addRow:@"เชเดอร์" symbol:@"paintpalette" to:rows];
  [panel.contentView addSubview:rows];

  const auto safe = self.view.safeAreaLayoutGuide;
  NSLayoutConstraint* width = [column.widthAnchor constraintEqualToConstant:372];
  width.priority = UILayoutPriorityDefaultHigh;
  NSLayoutConstraint* panelWidth = [panel.widthAnchor constraintEqualToConstant:300];
  panelWidth.priority = UILayoutPriorityDefaultHigh + 1;
  [NSLayoutConstraint activateConstraints:@[
    [column.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16],
    [column.centerYAnchor constraintEqualToAnchor:safe.centerYAnchor],
    width,
    [title.heightAnchor constraintEqualToAnchor:title.widthAnchor
                                     multiplier:title.image.size.height / std::max<CGFloat>(title.image.size.width, 1)],
    [_primary.heightAnchor constraintEqualToConstant:58],
    [_tools.heightAnchor constraintEqualToConstant:58],
    [credit.heightAnchor constraintEqualToConstant:38],
    [panel.leadingAnchor constraintGreaterThanOrEqualToAnchor:column.trailingAnchor constant:16],
    [panel.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16],
    [panel.centerYAnchor constraintEqualToAnchor:safe.centerYAnchor],
    panelWidth,
    [panel.widthAnchor constraintGreaterThanOrEqualToConstant:258],
    [rows.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor constant:16],
    [rows.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor constant:-16],
    [rows.topAnchor constraintEqualToAnchor:panel.topAnchor constant:12],
    [rows.bottomAnchor constraintEqualToAnchor:panel.bottomAnchor constant:-14],
    [_statusBadge.widthAnchor constraintEqualToConstant:42],
    [_statusBadge.heightAnchor constraintEqualToConstant:42],
    [_statusIcon.centerXAnchor constraintEqualToAnchor:_statusBadge.centerXAnchor],
    [_statusIcon.centerYAnchor constraintEqualToAnchor:_statusBadge.centerYAnchor],
    [state.heightAnchor constraintEqualToConstant:56],
  ]];

  [self showPhone];
  [self lookForGame];
  FindNewestBuild(^(NSInteger newest) { [self showNewestBuild:newest]; });
  NSNotificationCenter* center = NSNotificationCenter.defaultCenter;
  // The player may have been in Files meanwhile, moving the disc image in.
  [center addObserver:self selector:@selector(becameActive)
                 name:UIApplicationDidBecomeActiveNotification object:nil];
  for (NSNotificationName name in @[GCControllerDidConnectNotification, GCControllerDidDisconnectNotification]) {
    [center addObserver:self selector:@selector(showController) name:name object:nil];
  }
}

// The ring stays at the picture's own place from the left.
- (void)viewDidLayoutSubviews {
  [super viewDidLayoutSubviews];
  const CGSize image = _arena.image.size;
  const CGSize size = self.view.bounds.size;
  if (image.width > 0 && image.height > 0) {
    const CGFloat scale = std::max(size.width / image.width, size.height / image.height);
    _arena.frame = CGRectMake(0, 0, image.width * scale, image.height * scale);
  }
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  for (CAGradientLayer* shade in _shades) {
    shade.frame = self.view.bounds;
  }
  [CATransaction commit];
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

- (void)showPhone {
  const MemoryAllowance memory = AppMemoryAllowance();
  const double megabytes = memory.limit / (1024 * 1024);
  AppLog(@"memory limit %.0f MB, raised: %s", megabytes, memory.raised ? "yes" : "no");
  NSMutableAttributedString* text = [[NSMutableAttributedString alloc]
      initWithString:[NSString stringWithFormat:memory.raised ? @"●  ปลดแรมแล้ว · %.0f MB"
                                                              : @"●  ยังไม่ปลดแรม · %.0f MB", megabytes]];
  [text addAttribute:NSForegroundColorAttributeName
               value:memory.raised ? Color(0x4CD987) : Color(0xFFB347)
               range:NSMakeRange(0, 1)];
  NSTextAttachment* more = [NSTextAttachment
      textAttachmentWithImage:Symbol(@"info.circle", 12, Gold())];
  [text appendAttributedString:[[NSAttributedString alloc] initWithString:@"  "]];
  [text appendAttributedString:[NSAttributedString attributedStringWithAttachment:more]];
  _memory.attributedText = text;
  // The chip around the label is what VoiceOver finds.
  _memory.superview.superview.accessibilityLabel = memory.raised ? @"ปลดแรมแล้ว" : @"ยังไม่ปลดแรม";
  const size_t shaders = RecordedShaders();
  _shaders.text = shaders ? [NSString stringWithFormat:@"%zu รายการ", shaders] : @"ยังไม่มี";
  _saves.text = HasSaves() ? @"มีเซฟ" : @"ยังไม่มี";
  _picture.text = PictureSummary();
  [self showController];
}

- (void)showController {
  const BOOL connected = GCController.controllers.count > 0;
  _controller.text = connected ? @"เชื่อมต่อแล้ว" : @"ไม่ได้เชื่อมต่อ";
}

- (BOOL)isWorking {
  return _state == GameState::kChecking || _state == GameState::kUnpacking || _state == GameState::kVerifying;
}

- (void)becameActive {
  if (_finished || _failed || self.isWorking || _state == GameState::kReady ||
      _state == GameState::kImporting) {
    return;
  }
  [self lookForGame];
}

// Runs `work` away from the screen, and `then` with its answer unless something newer has begun.
- (void)run:(Finding (^)(Stop stop))work then:(void (^)(Finding found))then {
  if (_stop) {
    *_stop = true;
  }
  const Stop stop = std::make_shared<std::atomic<bool>>(false);
  _stop = stop;
  // One after another: two of them must not write the same folder.
  static dispatch_queue_t queue = dispatch_queue_create("launcher.files", DISPATCH_QUEUE_SERIAL);
  dispatch_async(queue, ^{
    const Finding found = *stop ? Finding{} : work(stop);
    dispatch_async(dispatch_get_main_queue(), ^{
      if (!*stop) {
        then(found);
      }
    });
  });
}

// For the bar on the panel, at most once for each hundredth.
- (game_files::Progress)progressUntil:(Stop)stop {
  __weak LauncherController* weakSelf = self;
  auto shown = std::make_shared<int>(-1);
  return [weakSelf, stop, shown](uint64_t done, uint64_t total) {
    const int percent = total ? int(done * 100 / total) : 100;
    if (percent != *shown) {
      *shown = percent;
      dispatch_async(dispatch_get_main_queue(), ^{
        if (!*stop) {
          [weakSelf showProgress:percent of:total];
        }
      });
    }
    return !*stop;
  };
}

- (void)showProgress:(int)percent of:(uint64_t)total {
  _progress.progress = percent / 100.0f;
  _detail.text = [NSString stringWithFormat:@"%d%% ของ %@ อย่าเพิ่งปิดแอป", percent, FileSize(total)];
}

// The unpacked game if there is one, or else a disc image to unpack.
- (void)lookForGame {
  [self show:{GameState::kChecking}];
  [self run:^Finding(Stop) {
    const Finding game = CheckGame({});
    if (game.state == GameState::kMissing && KnownDiscs().count == 0) {
      LeaveNote();
    }
    return game;
  } then:^(Finding game) {
    if (game.state == GameState::kReady || KnownDiscs().count == 0) {
      [self show:game];
    } else {
      [self tryDiscs:KnownDiscs() otherwise:game];
    }
  }];
}

// Unpacks the first disc that is right, or shows what is wrong with the first.
- (void)tryDiscs:(NSArray<NSURL*>*)discs otherwise:(Finding)game {
  [self show:{GameState::kChecking}];
  [self run:^Finding(Stop) {
    Finding first;
    for (NSUInteger i = 0; i < discs.count; ++i) {
      Finding found = CheckDisc(discs[i]);
      found.example = discs[i].path.UTF8String;
      AppLog(@"disc %@: state %d, %llu of %llu bytes", discs[i].lastPathComponent, int(found.state),
             (unsigned long long)found.has, (unsigned long long)found.needs);
      if (i == 0 || found.state == GameState::kReady) {
        first = found;
      }
      if (found.state == GameState::kReady) {
        break;
      }
    }
    if (first.state != GameState::kReady) {
      // Of no use, and it holds several GB.
      [NSFileManager.defaultManager removeItemAtURL:ImportedDisc() error:nil];
    }
    return first;
  } then:^(Finding disc) {
    if (disc.state == GameState::kReady) {
      [self unpack:[NSURL fileURLWithPath:@(disc.example.c_str())] bytes:disc.needs];
    } else {
      [self show:game.state == GameState::kMissing ? disc : game];
    }
  }];
}

- (void)unpack:(NSURL*)url bytes:(uint64_t)bytes {
  const uint64_t free = FreeStorage();
  if (free < bytes + kSpareStorage) {
    [self show:{GameState::kNoSpace, free, bytes + kSpareStorage}];
    return;
  }
  [self show:{GameState::kUnpacking}];
  UIApplication.sharedApplication.idleTimerDisabled = YES;
  [self run:^Finding(Stop stop) {
    const GameState state = UnpackDisc(url, [self progressUntil:stop]);
    return state == GameState::kReady ? CheckGame({}) : Finding{state, FreeStorage(), bytes + kSpareStorage};
  } then:^(Finding found) {
    UIApplication.sharedApplication.idleTimerDisabled = NO;
    [self show:found];
  }];
}

- (void)verify {
  if (game_files::ReadList(FileList()).empty()) {
    [self tell:@"ตรวจทั้งหมดไม่ได้" text:@"ต้องให้แอปแตกไฟล์ ISO เองก่อน จึงจะมีรายการไว้เทียบ"];
    return;
  }
  [self show:{GameState::kVerifying}];
  UIApplication.sharedApplication.idleTimerDisabled = YES;
  [self run:^Finding(Stop stop) {
    return CheckGame([self progressUntil:stop]);
  } then:^(Finding found) {
    UIApplication.sharedApplication.idleTimerDisabled = NO;
    [self show:found];
    if (found.state == GameState::kReady) {
      [self tell:found.changed ? @"พบไฟล์ที่ไม่ตรงกับแผ่น" : @"ไฟล์เกมครบและถูกต้อง"
            text:found.changed
                     ? [NSString stringWithFormat:@"%zu ไฟล์ เช่น %s\nถ้าเป็น mods ที่ลงเองก็เล่นได้เลย "
                                                   "ถ้าไม่ใช่ ให้เลือก ISO เพื่อแตกไฟล์ใหม่",
                                                  found.changed, found.example.c_str()]
                     : [NSString stringWithFormat:@"ตรวจครบทุกไบต์ %zu ไฟล์", found.files]];
    }
  }];
}

- (void)show:(Finding)found {
  AppLog(@"game: state %d, files %zu, changed %zu %s", int(found.state), found.files, found.changed,
         found.example.c_str());
  _state = found.state;
  _game = found.state == GameState::kReady ? GameFolder() : nil;
  NSString* symbol = @"exclamationmark";
  UIColor* tint = Gold();
  switch (found.state) {
    case GameState::kChecking:
      _status.text = @"กำลังตรวจไฟล์เกม…";
      _detail.text = @"";
      break;
    case GameState::kImporting:
      _status.text = @"กำลังนำเข้าไฟล์ ISO…";
      _detail.text = @"ไฟล์ใหญ่อาจใช้เวลาหลายนาที อย่าเพิ่งปิดแอป";
      break;
    case GameState::kUnpacking:
      _status.text = @"กำลังแตกไฟล์ลงโฟลเดอร์ Game…";
      _detail.text = @"อย่าเพิ่งปิดแอป";
      break;
    case GameState::kVerifying:
      _status.text = @"กำลังตรวจไฟล์ทั้งหมด…";
      _detail.text = @"";
      break;
    case GameState::kMissing:
      _status.text = @"ยังไม่มีไฟล์เกม";
      _detail.text = @"เลือกไฟล์ ISO แล้วแอปจะแตกไฟล์ให้เอง";
      break;
    case GameState::kUnreadable:
      _status.text = @"อ่านไฟล์ ISO ไม่ได้";
      _detail.text = @"ลองเลือกไฟล์ใหม่อีกครั้ง";
      break;
    case GameState::kNotDisc:
      _status.text = @"ไฟล์นี้ไม่ใช่แผ่นเกม Xbox 360";
      _detail.text = @"ต้องเป็นไฟล์ ISO ที่ยังไม่บีบอัด";
      break;
    case GameState::kWrongDisc:
      _status.text = @"เกมนี้ไม่ใช่รุ่นที่รองรับ";
      _detail.text = @"ต้องเป็น WWE 2K17 USA/Europe (Media ID 4F44F525)";
      break;
    case GameState::kCutOff:
      _status.text = @"ไฟล์ ISO ไม่ครบ";
      _detail.text = [NSString stringWithFormat:@"มี %@ แต่ต้องมีอย่างน้อย %@ โหลดหรือคัดลอกใหม่",
                                                FileSize(found.has), FileSize(found.needs)];
      break;
    case GameState::kNoSpace:
      _status.text = @"พื้นที่ในเครื่องไม่พอ";
      _detail.text = [NSString stringWithFormat:@"ว่าง %@ ต้องใช้ %@", FileSize(found.has), FileSize(found.needs)];
      break;
    case GameState::kIncomplete:
      _status.text = @"ไฟล์เกมไม่ครบ";
      _detail.text = [NSString stringWithFormat:@"หายไป %zu ไฟล์ เช่น %s เลือก ISO เพื่อแตกใหม่",
                                                found.files, found.example.c_str()];
      break;
    case GameState::kReady:
      _status.text = @"ไฟล์เกมพร้อมแล้ว";
      _detail.text = found.changed
          ? [NSString stringWithFormat:@"มีไฟล์ที่แก้ไข %zu ไฟล์ (mods)", found.changed]
          : @"กดเข้าสังเวียนเพื่อเริ่ม";
      symbol = @"checkmark";
      tint = Color(0x4CD987);
      break;
  }
  const BOOL ready = found.state == GameState::kReady;
  const BOOL working = self.isWorking || found.state == GameState::kImporting;
  _program.text = ready || found.state == GameState::kVerifying ? @"✓ พบแล้ว" : working ? @"…" : @"ยังไม่พบ";
  _files.text = !ready ? (working ? @"…" : @"ไม่พร้อม")
      : found.files ? [NSString stringWithFormat:@"%zu ไฟล์", found.files] : @"✓ มีโฟลเดอร์ Game";
  [self showIcon:working ? @"hourglass" : symbol color:tint];
  const BOOL longWork = found.state == GameState::kUnpacking || found.state == GameState::kVerifying;
  _progress.progress = 0;
  _progress.alpha = longWork ? 1 : 0;
  if (longWork) {
    [self showPrimary:@"ยกเลิก" symbol:@"xmark" enabled:YES];
  } else if (ready || working) {
    [self showPrimary:@"เข้าสังเวียน" symbol:@"play.fill" enabled:ready];
  } else {
    [self showPrimary:@"เลือกไฟล์ ISO" symbol:@"opticaldisc" enabled:YES];
  }
}

- (void)showIcon:(NSString*)symbol color:(UIColor*)color {
  _statusIcon.image = Symbol(symbol, 19, color);
  _statusBadge.backgroundColor = [color colorWithAlphaComponent:0.16];
}

- (void)showPrimary:(NSString*)title symbol:(NSString*)symbol enabled:(BOOL)enabled {
  UIButtonConfiguration* configuration = _primary.configuration;
  configuration.image = Symbol(symbol, 16, UIColor.whiteColor);
  _primary.configuration = configuration;
  SetTitle(_primary, title, 20, UIColor.whiteColor);
  _primary.enabled = enabled;
  _primary.alpha = enabled ? 1 : 0.55;
}

- (void)primaryTapped {
  if (_failed) {
    _finished = YES;
  } else if (_state == GameState::kUnpacking || _state == GameState::kVerifying) {
    const BOOL unpacking = _state == GameState::kUnpacking;
    *_stop = true;
    UIApplication.sharedApplication.idleTimerDisabled = NO;
    if (!unpacking) {
      [self lookForGame];
      return;
    }
    // Looking again would start over with the same disc. The copy goes as soon as the work lets go.
    [NSFileManager.defaultManager removeItemAtURL:ImportedDisc() error:nil];
    [self show:{GameState::kMissing}];
  } else if (_state != GameState::kReady) {
    [self pickDisc];
  } else {
    [self showPrimary:@"กำลังเข้าเกม…" symbol:@"hourglass" enabled:NO];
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
  if (_stop) {
    *_stop = true;
  }
  [self show:{GameState::kImporting}];
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController*)picker {
  AppLog(@"disc picker: cancelled");
  [self lookForGame];
}

- (void)documentPicker:(UIDocumentPickerViewController*)picker
    didPickDocumentsAtURLs:(NSArray<NSURL*>*)urls {
  AppLog(@"disc picker: %lu files", (unsigned long)urls.count);
  if (urls.count == 0) {
    [self lookForGame];
  } else if (KeepDisc(urls[0])) {
    [self tryDiscs:@[ImportedDisc()] otherwise:{}];
  } else {
    [self show:{GameState::kUnreadable}];
  }
}

- (void)tell:(NSString*)title text:(NSString*)text {
  UIAlertController* alert = [UIAlertController alertControllerWithTitle:title message:text
                                                          preferredStyle:UIAlertControllerStyleAlert];
  [alert addAction:[UIAlertAction actionWithTitle:@"ตกลง" style:UIAlertActionStyleDefault handler:nil]];
  [self presentViewController:alert animated:YES completion:nil];
}

- (void)openFiles:(UIButton*)button {
  if (self.isWorking || _state == GameState::kImporting) {
    return;
  }
  UIAlertController* menu = [UIAlertController
      alertControllerWithTitle:@"ไฟล์เกม"
                       message:@"ลง mods: เปิดแอปไฟล์ > ใน iPhone ของฉัน > WWE 2K17 > Game แล้ววางไฟล์ทับชื่อเดิม"
                preferredStyle:UIAlertControllerStyleActionSheet];
  const auto add = [&](NSString* title, UIAlertActionStyle style, void (^action)(void)) {
    [menu addAction:[UIAlertAction actionWithTitle:title style:style
                                           handler:^(UIAlertAction*) { if (action) action(); }]];
  };
  add(@"เลือก ISO แล้วแตกไฟล์ใหม่", UIAlertActionStyleDefault, ^{ [self pickDisc]; });
  if (_state == GameState::kReady) {
    add(@"ตรวจสอบไฟล์เกมทั้งหมด", UIAlertActionStyleDefault, ^{ [self verify]; });
  }
  for (NSURL* disc in KnownDiscs()) {
    NSNumber* size = nil;
    [disc getResourceValue:&size forKey:NSURLFileSizeKey error:nil];
    NSString* title = [NSString stringWithFormat:@"ลบ %@ (%@)", disc.lastPathComponent,
                                                 FileSize(size.unsignedLongLongValue)];
    add(title, UIAlertActionStyleDestructive, ^{
      [NSFileManager.defaultManager removeItemAtURL:disc error:nil];
      [self lookForGame];
    });
  }
  add(@"ปิด", UIAlertActionStyleCancel, nil);
  menu.popoverPresentationController.sourceView = button;
  menu.popoverPresentationController.sourceRect = button.bounds;
  [self presentViewController:menu animated:YES completion:nil];
}

- (void)showNewestBuild:(NSInteger)newest {
  AppLog(@"newest build: %ld", long(newest));
  _newestBuild = newest;
  if (newest > AppBuild()) {
    SetTitle(_update, @"มีอัปเดต", 11.5, Gold());
  }
}

- (void)updateTapped {
  _update.enabled = NO;
  FindNewestBuild(^(NSInteger newest) {
    self->_update.enabled = YES;
    [self showNewestBuild:newest];
    if (newest <= AppBuild()) {
      [self tell:newest ? @"เป็นรุ่นล่าสุดแล้ว" : @"เช็กอัปเดตไม่ได้"
            text:newest ? [NSString stringWithFormat:@"Build %ld", long(AppBuild())]
                        : @"ตรวจอินเทอร์เน็ตแล้วลองใหม่"];
      return;
    }
    UIAlertController* alert = [UIAlertController
        alertControllerWithTitle:[NSString stringWithFormat:@"มี Build %ld แล้ว", long(newest)]
                         message:[NSString stringWithFormat:
            @"เครื่องนี้เป็น Build %ld เปิดหน้าโหลดแล้วลงทับด้วย ESign ไฟล์เกมและเซฟยังอยู่", long(AppBuild())]
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"ไว้ก่อน" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"เปิดหน้าโหลด" style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction*) { [self open:BuildPage(newest)]; }]];
    [self presentViewController:alert animated:YES completion:nil];
  });
}

- (void)showMemory {
  [self presentViewController:[MemorySheet new] animated:YES completion:nil];
}

- (void)showSupport {
  [self presentViewController:[SupportSheet new] animated:YES completion:nil];
}

- (void)openContact {
  [self open:[NSURL URLWithString:kContact]];
}

- (void)open:(NSURL*)url {
  [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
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
  _picture.text = PictureSummary();
}

// The app's log and the last run's.
- (NSArray<NSURL*>*)logs {
  NSURL* run = LatestLog();
  return run ? @[AppLogFile(), run] : @[AppLogFile()];
}

- (void)viewDidAppear:(BOOL)animated {
  [super viewDidAppear:animated];
  if (TakeGameCrashed()) {
    AppLog(@"the last run ended in the middle of the game");
    [self reportCrash:YES];
  }
}

- (void)reportTapped {
  [self reportCrash:_failed];
}

- (void)reportCrash:(BOOL)crashed {
  [self presentViewController:[[ReportSheet alloc] initWithLogs:self.logs crashed:crashed]
                     animated:YES completion:nil];
}

- (void)showFailure {
  _failed = YES;
  _finished = NO;
  self.view.userInteractionEnabled = YES;
  _status.text = @"เปิดเกมไม่สำเร็จ";
  _detail.text = @"กดแจ้งบัคเพื่อส่งถึงผู้พัฒนาโดยตรง";
  [self showIcon:@"xmark" color:Color(0xFF4A60)];
  [self showPrimary:@"ปิดแอป" symbol:@"xmark" enabled:YES];
  // Only the log can still be sent.
  for (UIButton* button in _tools.arrangedSubviews) {
    button.enabled = button == _report;
    button.alpha = button.enabled ? 1 : 0.5;
  }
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
  return _controller.game.path;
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
