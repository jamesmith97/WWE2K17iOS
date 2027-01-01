#import "background_shaders.h"
#import "frame_capture.h"
#import "game_settings.h"
#import "metal_functions.h"
#import "mods.h"
#include "device_profile.h"
#include "glass.h"
#include "heat_saver.h"
#import "shader_store_sharing.h"

#include "../renderer_options.h"

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstdlib>
#include <iterator>
#include <span>
#include <string>
#include <string_view>

#include <sys/utsname.h>

#import <QuartzCore/QuartzCore.h>

#include <rex/logging/log_category.h>
#include <rex/settings_registry.h>

#include "../body_status.h"

// In game_fixes.cpp.
extern std::atomic<bool> g_scene_multisampling;
extern std::atomic<float> g_shadow_strength;
extern std::atomic<float> g_shadow_softness;
extern std::atomic<float> g_crowd_share;
extern std::atomic<float> g_blood_rate;
extern std::atomic<float> g_hair_softness;
extern std::atomic<void (*)(float, float, uint32_t, uint32_t)> g_spill_blood;
extern std::atomic<void (*)()> g_clean_mat;

namespace {
struct Choice {
  const char* title;
  const char* value;
};

struct GraphicsOption {
  const char* title;
  const char* setting;
  const char* pairedSetting;
  std::span<const Choice> choices;
  bool restart;
  // The value in effect when nothing is saved, for options the launcher offers.
  const char* initial = nullptr;
  // Whether the option does anything with the Metal driver, which reads few of these settings.
  bool metal = false;
};

constexpr Choice kResolution[] = {{"1×", "1"}, {"2×", "2"}};
constexpr Choice kAntialiasing[] = {{"ปิด", "none"}, {"FXAA", "fxaa"}};
constexpr Choice kFrameRate[] = {{"ไม่จำกัด", "0"}, {"30 FPS", "30"}, {"60 FPS", "60"}};
constexpr Choice kReadback[] = {{"ปิด", "none"}, {"เร็ว", "fast"}, {"เต็ม", "full"}};
constexpr Choice kTextureCompatibility[] = {{"ปิด", "false"}, {"เปิด", "true"}};
constexpr Choice kTextureFiltering[] = {{"ตามเกม", "-1"}, {"ปิด", "0"}, {"2×", "2"}, {"4×", "3"},
                                      {"8×", "4"}, {"16×", "5"}};
constexpr Choice kCommandBatching[] = {{"ปิด", "true"}, {"เปิด", "false"}};
constexpr Choice kDisplayDensity[] = {{"ลดลง", "false"}, {"เต็ม", "true"}};
constexpr Choice kGammaTarget[] = {{"sRGB", "false"}, {"16 บิต", "true"}};
constexpr GraphicsOption kGraphicsOptions[] = {
    {"จำกัดเฟรมเรต", "gpu.frame_limit", nullptr, kFrameRate, false, "0", true},
    {"อ่านข้อมูลกลับจาก GPU", "gpu.xenos.readback_resolve", nullptr, kReadback, false},
    {"โหมดเข้ากันได้ของเท็กซ์เจอร์", "gpu.xenos.allow_invalid_fetch_constants", nullptr,
     kTextureCompatibility, false},
    {"พื้นผิวระยะไกล (Texture filtering)", "gpu.anisotropic_override", nullptr, kTextureFiltering, true,
     "3", true},
    {"รวมชุดคำสั่ง GPU", "gpu.vulkan.submit_on_primary_buffer_end", nullptr, kCommandBatching, false},
    {"ความละเอียดจอ", "ui.sdl.high_pixel_density", nullptr, kDisplayDensity, true, "false"},
    {"รูปแบบแกมมา", "gpu.xenos.gamma_render_target_as_unorm16", nullptr, kGammaTarget, true},
    {"ความละเอียดภาพเกม", "gpu.resolution_scale_x", "gpu.resolution_scale_y",
     kResolution, true, "1"},
    {"ลบรอยหยัก", "gpu.xenos.swap_post_effect", nullptr, kAntialiasing, true, "none"},
};

constexpr size_t kTextureFilteringOption = 3;
static_assert(std::string_view(kGraphicsOptions[kTextureFilteringOption].setting) ==
              "gpu.anisotropic_override");

NSString* SettingKey(const GraphicsOption& option) {
  return [@"ReXGlue." stringByAppendingString:[NSString stringWithUTF8String:option.setting]];
}

const Choice* SavedChoice(const GraphicsOption& option) {
  NSString* stored = [NSUserDefaults.standardUserDefaults stringForKey:SettingKey(option)];
  if (!stored) {
    return nullptr;
  }
  const std::string_view value(stored.UTF8String);
  const auto match = std::ranges::find_if(option.choices,
      [value](const Choice& choice) { return choice.value == value; });
  return match == option.choices.end() ? nullptr : &*match;
}
}  // namespace

namespace {
// The game always draws at 720p. The larger outputs are made from that picture with a sharp filter,
// which costs far less than MetalFX: that took about 3.5 ms of each frame on an iPhone 14 Pro Max.
constexpr NSInteger kPictureQualities = 3;
NSString* const kPictureQualityPreference = @"PictureQuality";

NSInteger PictureQuality() {
  const NSInteger saved = [NSUserDefaults.standardUserDefaults integerForKey:kPictureQualityPreference];
  return std::clamp<NSInteger>(saved, 0, kPictureQualities - 1);
}

UISegmentedControl* PictureQualityControl() {
  UISegmentedControl* control = [[UISegmentedControl alloc]
      initWithItems:@[@"720p", @"1080p", @"เต็มจอ"]];
  control.selectedSegmentIndex = PictureQuality();
  [control addAction:[UIAction actionWithHandler:^(UIAction* action) {
    [NSUserDefaults.standardUserDefaults
        setInteger:((UISegmentedControl*)action.sender).selectedSegmentIndex
            forKey:kPictureQualityPreference];
    ApplyPictureQuality();
  }] forControlEvents:UIControlEventValueChanged];
  return control;
}

NSString* const kFxaaPreference = @"FXAA";

UISwitch* FxaaControl() {
  UISwitch* control = [UISwitch new];
  control.on = [NSUserDefaults.standardUserDefaults boolForKey:kFxaaPreference];
  [control addAction:[UIAction actionWithHandler:^(UIAction* action) {
    [NSUserDefaults.standardUserDefaults setBool:((UISwitch*)action.sender).isOn
                                          forKey:kFxaaPreference];
    ApplyPictureQuality();
  }] forControlEvents:UIControlEventValueChanged];
  return control;
}

NSString* const kKeepPictureWhenHotPreference = @"KeepPictureWhenHot";
HeatSaver g_heat_saver;
int g_saving = 0;

UISwitch* HeatSaverControl() {
  UISwitch* control = [UISwitch new];
  control.on =
      ![NSUserDefaults.standardUserDefaults boolForKey:kKeepPictureWhenHotPreference];
  [control addAction:[UIAction actionWithHandler:^(UIAction* action) {
    [NSUserDefaults.standardUserDefaults setBool:!((UISwitch*)action.sender).isOn
                                          forKey:kKeepPictureWhenHotPreference];
    g_heat_saver.Reset();
    g_saving = 0;
    ApplyPictureQuality();
  }] forControlEvents:UIControlEventValueChanged];
  return control;
}

NSString* const kHideBodiesPreference = @"HideBodyStatus";

UISwitch* BodyStatusControl() {
  UISwitch* control = [UISwitch new];
  control.on = ![NSUserDefaults.standardUserDefaults boolForKey:kHideBodiesPreference];
  [control addAction:[UIAction actionWithHandler:^(UIAction* action) {
    [NSUserDefaults.standardUserDefaults setBool:!((UISwitch*)action.sender).isOn
                                          forKey:kHideBodiesPreference];
    ApplyPictureQuality();
  }] forControlEvents:UIControlEventValueChanged];
  return control;
}

NSString* const kCleanMatPreference = @"CleanMat";

UISwitch* MatBloodControl() {
  UISwitch* control = [UISwitch new];
  control.on = ![NSUserDefaults.standardUserDefaults boolForKey:kCleanMatPreference];
  [control addAction:[UIAction actionWithHandler:^(UIAction* action) {
    [NSUserDefaults.standardUserDefaults setBool:!((UISwitch*)action.sender).isOn
                                          forKey:kCleanMatPreference];
    ApplyPictureQuality();
  }] forControlEvents:UIControlEventValueChanged];
  return control;
}

NSString* const kMultisamplingPreference = @"SceneMultisampling";

UISwitch* MultisamplingControl() {
  UISwitch* control = [UISwitch new];
  control.on = [NSUserDefaults.standardUserDefaults boolForKey:kMultisamplingPreference];
  [control addAction:[UIAction actionWithHandler:^(UIAction* action) {
    [NSUserDefaults.standardUserDefaults setBool:((UISwitch*)action.sender).isOn
                                          forKey:kMultisamplingPreference];
    ApplyPictureQuality();
  }] forControlEvents:UIControlEventValueChanged];
  return control;
}

// Choices saved by their titles. 1 stands for the game as it is without the option.
struct LevelChoice {
  NSString* title;
  float value;
};

struct LevelOption {
  NSString* preference;
  std::atomic<float>& value;
  std::span<const LevelChoice> choices;
  // The choice before the player makes one.
  float initial = 1.0f;
};

const LevelChoice kShadowStrengths[] = {
    {@"ปิด", 0.0f}, {@"อ่อน", 0.5f}, {@"ตามเกม", 1.0f}, {@"เข้ม", 1.8f}};
const LevelChoice kShadowEdges[] = {{@"นุ่ม", 1.8f}, {@"ตามเกม", 1.0f}, {@"คม", 0.4f}};
const LevelOption kShadowStrength = {@"ShadowStrength", g_shadow_strength, kShadowStrengths};
const LevelChoice kCrowdShares[] = {
    {@"ปิด", 0.0f}, {@"น้อย", 0.25f}, {@"ครึ่งหนึ่ง", 0.5f}, {@"ตามเกม", 1.0f}};
const LevelChoice kBloodRates[] = {
    {@"ตามเกม", 1.0f}, {@"บ่อย", 4.0f}, {@"บ่อยมาก", 10.0f}};
const LevelChoice kHairSwings[] = {
    {@"ตามเกม", 1.0f}, {@"นุ่ม", 0.45f}, {@"นุ่มมาก", 0.3f}};
// The driver's levels.
const LevelChoice kSharpnesses[] = {
    {@"นุ่ม", 0.0f}, {@"ปกติ", 1.0f}, {@"คม", 2.0f}, {@"คมสุด", 3.0f}};
std::atomic<float> g_sharpness{1.0f};
const LevelOption kShadowEdge = {@"ShadowEdge", g_shadow_softness, kShadowEdges};
const LevelOption kCrowd = {@"CrowdShare", g_crowd_share, kCrowdShares};
const LevelOption kSharpness = {@"Sharpness", g_sharpness, kSharpnesses};
const LevelOption kBlood = {@"BloodRate", g_blood_rate, kBloodRates, 4.0f};
const LevelOption kHair = {@"HairSwing", g_hair_softness, kHairSwings, 0.45f};
const LevelOption* const kLevelOptions[] = {&kShadowStrength, &kShadowEdge, &kCrowd, &kSharpness,
                                            &kBlood, &kHair};

// The saved choice, or else the option's initial one.
NSUInteger LevelIndex(const LevelOption& option) {
  NSString* saved = [NSUserDefaults.standardUserDefaults stringForKey:option.preference];
  NSUInteger own = 0;
  for (NSUInteger i = 0; i < option.choices.size(); ++i) {
    if ([option.choices[i].title isEqualToString:saved]) {
      return i;
    }
    if (option.choices[i].value == option.initial) {
      own = i;
    }
  }
  return own;
}

UISegmentedControl* LevelControl(const LevelOption& option) {
  UISegmentedControl* control = [UISegmentedControl new];
  for (const LevelChoice& choice : option.choices) {
    [control insertSegmentWithTitle:choice.title
                            atIndex:control.numberOfSegments
                           animated:NO];
  }
  control.selectedSegmentIndex = LevelIndex(option);
  const LevelOption* shown = &option;
  [control addAction:[UIAction actionWithHandler:^(UIAction* action) {
    const NSInteger index = ((UISegmentedControl*)action.sender).selectedSegmentIndex;
    [NSUserDefaults.standardUserDefaults setObject:shown->choices[index].title
                                            forKey:shown->preference];
    ApplyPictureQuality();
  }] forControlEvents:UIControlEventValueChanged];
  return control;
}

// The picture's tone: four numbers from -100 to 100, 0 for the game's own. The driver applies them
// (sharp_upscale.metal).
struct TonePart {
  NSString* title;
  NSString* preference;
};
const TonePart kToneParts[] = {{@"ความสว่าง", @"ToneBrightness"},
                               {@"คอนทราสต์", @"ToneContrast"},
                               {@"ความสดของสี", @"ToneSaturation"},
                               {@"สีเย็น / สีอุ่น", @"ToneWarmth"}};
using ToneValues = std::array<int, std::size(kToneParts)>;
struct TonePreset {
  NSString* title;
  ToneValues values;
};
const TonePreset kTonePresets[] = {
    {@"ตามเกม", {0, 0, 0, 0}},         {@"สดใส", {10, 25, 35, 0}},
    {@"ถ่ายทอดสด", {20, 15, 15, -15}},  {@"อบอุ่น", {5, 15, 10, 45}},
    {@"เย็น", {0, 20, 0, -45}},         {@"ภาพยนตร์", {-10, 45, -25, 20}},
    {@"ขาวดำ", {0, 30, -100, 0}}};

ToneValues SavedTone() {
  ToneValues values;
  for (size_t i = 0; i < values.size(); ++i) {
    values[i] = int([NSUserDefaults.standardUserDefaults integerForKey:kToneParts[i].preference]);
  }
  return values;
}

void SaveTone(const ToneValues& values) {
  for (size_t i = 0; i < values.size(); ++i) {
    [NSUserDefaults.standardUserDefaults setInteger:values[i] forKey:kToneParts[i].preference];
  }
}

NSString* ToneName(const ToneValues& values) {
  const auto preset = std::ranges::find(kTonePresets, values, &TonePreset::values);
  return preset == std::end(kTonePresets) ? @"กำหนดเอง" : preset->title;
}

void ApplyTone() {
  if (const auto setTone = MetalFunction<void (*)(float, float, float, float)>("RexMetalSetTone")) {
    const ToneValues values = SavedTone();
    setTone(values[0] / 100.0f, values[1] / 100.0f, values[2] / 100.0f, values[3] / 100.0f);
  }
}

UILabel* PictureQualityHelp() {
  UILabel* label = [UILabel new];
  label.text = @"เกมวาดภาพที่ 720p เสมอ แบบ 1080p และเต็มจอขยายภาพให้คมโดยแทบไม่กินแรงเครื่อง";
  label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
  label.textColor = UIColor.secondaryLabelColor;
  label.numberOfLines = 0;
  return label;
}
}  // namespace

namespace {
// The model whose recommended settings were last filled in.
NSString* const kTunedModelPreference = @"TunedForModel";

std::string ModelIdentifier() {
  utsname system{};
  return uname(&system) == 0 ? system.machine : "";
}

void UseRecommendedSettings(bool keepSaved) {
  const device::Profile profile = device::ProfileFor(ModelIdentifier());
  NSUserDefaults* preferences = NSUserDefaults.standardUserDefaults;
  const auto save = [&](NSString* key, id value) {
    if (!keepSaved || ![preferences objectForKey:key]) {
      [preferences setObject:value forKey:key];
    }
  };
  save(kPictureQualityPreference, @(profile.pictureQuality));
  save(kFxaaPreference, @(profile.fxaa));
  save(kMultisamplingPreference, @(profile.multisampling));
  if (!keepSaved) {
    for (const LevelOption* option : kLevelOptions) {
      // Not a matter of the phone.
      if (option != &kBlood && option != &kHair) {
        [preferences removeObjectForKey:option->preference];
      }
    }
  }
  save(SettingKey(kGraphicsOptions[kTextureFilteringOption]), @(profile.anisotropic));
}

UIView* RecommendedSettingsRow(void (^close)(void)) {
  const std::string_view known = device::Name(ModelIdentifier());
  NSString* name = known.empty() ? @"เครื่องนี้" : [NSString stringWithUTF8String:known.data()];
  UILabel* label = [UILabel new];
  label.text = [NSString stringWithFormat:@"ครั้งแรกที่เปิด แอปตั้งค่าภาพให้เหมาะกับ %@ แล้ว", name];
  label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
  label.textColor = UIColor.secondaryLabelColor;
  label.numberOfLines = 0;
  UIButton* reset = [UIButton buttonWithType:UIButtonTypeSystem];
  [reset setTitle:@"ใช้ค่าแนะนำ" forState:UIControlStateNormal];
  [reset setContentCompressionResistancePriority:UILayoutPriorityRequired
                                         forAxis:UILayoutConstraintAxisHorizontal];
  // The panel shows the new choices when it opens again.
  [reset addAction:[UIAction actionWithHandler:^(UIAction*) {
    UseRecommendedSettings(false);
    close();
  }] forControlEvents:UIControlEventTouchUpInside];
  UIStackView* row = [[UIStackView alloc] initWithArrangedSubviews:@[label, reset]];
  row.spacing = 12;
  row.alignment = UIStackViewAlignmentCenter;
  return row;
}
}  // namespace

void TuneForDevice() {
  if (!UsesMetalDriver()) {
    return;
  }
  NSUserDefaults* preferences = NSUserDefaults.standardUserDefaults;
  NSString* model = [NSString stringWithUTF8String:ModelIdentifier().c_str()];
  NSString* tuned = [preferences stringForKey:kTunedModelPreference];
  if ([tuned isEqualToString:model]) {
    return;
  }
  // Settings that came from another phone, in a backup, do not fit this one.
  UseRecommendedSettings(tuned == nil);
  [preferences setObject:model forKey:kTunedModelPreference];
}

NSString* PictureSummary() {
  if (!UsesMetalDriver()) {
    return @"720p";
  }
  static NSString* const kNames[] = {@"720p", @"720p → 1080p", @"720p → เต็มจอ"};
  const BOOL fxaa = [NSUserDefaults.standardUserDefaults boolForKey:kFxaaPreference];
  const BOOL multisampling =
      [NSUserDefaults.standardUserDefaults boolForKey:kMultisamplingPreference];
  NSMutableString* changes = [NSMutableString string];
  const auto add = [changes](NSString* name, const LevelOption& option) {
    const LevelChoice& choice = option.choices[LevelIndex(option)];
    if (choice.value != 1.0f) {
      [changes appendFormat:@" %@: %@", name, choice.title];
    }
  };
  add(@"เงา", kShadowStrength);
  add(@"ผู้ชม", kCrowd);
  add(@"ความคม", kSharpness);
  if (const ToneValues tone = SavedTone(); tone != ToneValues{}) {
    [changes appendFormat:@" โทน: %@", ToneName(tone)];
  }
  return [NSString stringWithFormat:@"%@%@%@%@", kNames[PictureQuality()], fxaa ? @" + FXAA" : @"",
                                    multisampling ? @" + MSAA" : @"", changes];
}

void ApplyPictureQuality() {
  for (const LevelOption* option : kLevelOptions) {
    option->value = option->choices[LevelIndex(*option)].value;
  }
  if (g_saving >= 2) {
    g_crowd_share = std::min(g_crowd_share.load(), 0.25f);
  }
  g_body_status = ![NSUserDefaults.standardUserDefaults boolForKey:kHideBodiesPreference];
  g_scene_multisampling =
      !UsesMetalDriver() ||
      [NSUserDefaults.standardUserDefaults boolForKey:kMultisamplingPreference];
  const bool matBlood = ![NSUserDefaults.standardUserDefaults boolForKey:kCleanMatPreference];
  const auto cleanMat = MetalFunction<void (*)()>("RexMetalCleanMat");
  g_clean_mat = cleanMat;
  g_spill_blood = matBlood ? MetalFunction<void (*)(float, float, uint32_t, uint32_t)>(
                                 "RexMetalSpillBlood")
                           : nullptr;
  if (!matBlood && cleanMat) {
    cleanMat();
  }
  const auto setOutput = MetalFunction<bool (*)(uint32_t, uint32_t)>("RexMetalSetOutput");
  if (!setOutput) {
    return;
  }
  const NSInteger quality = PictureQuality();
  uint32_t height = 720;
  if (quality == 1) {
    height = 1080;
  } else if (quality == 2) {
    // The screen's short side, up to twice the game's height, as far as the picture gains from it.
    const CGSize screen = UIScreen.mainScreen.nativeBounds.size;
    height = std::clamp<uint32_t>(uint32_t(std::min(screen.width, screen.height)), 720, 1440);
  }
  if (g_saving >= 1) {
    height = std::min<uint32_t>(height, g_saving >= 3 ? 720 : 1080);
  }
  setOutput(height, height > 720);
  if (const auto setFxaa = MetalFunction<void (*)(bool)>("RexMetalSetFxaa")) {
    setFxaa(g_saving < 2 && [NSUserDefaults.standardUserDefaults boolForKey:kFxaaPreference]);
  }
  if (const auto setSharpness = MetalFunction<void (*)(uint32_t)>("RexMetalSetSharpness")) {
    setSharpness(uint32_t(g_sharpness.load()));
  }
  ApplyTone();
}

void SavePowerWhenHot(double fps) {
  // Also true while the screen is mirrored to a TV.
  static bool recording = false;
  if (const bool now = UIScreen.mainScreen.isCaptured; now != recording) {
    recording = now;
    REXLOG_INFO("Screen recording or mirroring: {}", now ? "on" : "off");
    g_heat_saver.SetRecording(now);
  }
  if (!UsesMetalDriver() ||
      [NSUserDefaults.standardUserDefaults boolForKey:kKeepPictureWhenHotPreference]) {
    return;
  }
  double aim = 60.0;
  if (const auto limit = rex::GetSettingsRegistry().Find("gpu.frame_limit")) {
    const double chosen = std::atof((*limit)->GetText().c_str());
    aim = chosen > 0.0 ? std::min(chosen, aim) : aim;
  }
  const int heat = int(NSProcessInfo.processInfo.thermalState);
  const int saving =
      g_heat_saver.Update(CACurrentMediaTime(), heat, MatchRunning(), fps, aim);
  if (saving != g_saving) {
    REXLOG_INFO("Heat: state {}, {:.0f} FPS, {}; picture saving {} to {}", heat, fps,
                MatchRunning() ? "match" : "no match", g_saving, saving);
    g_saving = saving;
    ApplyPictureQuality();
  }
}

bool SavingPower() {
  return g_saving > 0;
}

void AppendGraphicsPreferences(std::vector<std::string>& arguments) {
  if (UsesMetalDriver()) {
    std::string options;
    // The driver has its own copy of this option, under its own name.
    if (const Choice* choice = SavedChoice(kGraphicsOptions[kTextureFilteringOption])) {
      options += std::string("--anisotropic_override=") + choice->value + " ";
    }
    // Megabytes of textures and seconds unused, in place of 384 and 30, and the smallest heap for
    // them, in place of 32 MB: a heap goes back to the system only once nothing is left in it.
    options += "--texture_cache_memory_limit_soft=256 --texture_cache_memory_limit_soft_lifetime=10 "
               "--metal_heap_min_bytes=16777216 ";
    // A draw waits for a shader that was not compiled before.
    options += "--metal_compile_thread_qos=user-initiated ";
    if (device::IsShortOfMemory(NSProcessInfo.processInfo.physicalMemory)) {
      options += "--texture_cache_memory_limit_hard=640 ";  // In place of 768.
    }
    if (const char* given = std::getenv("REX_METAL_OPTIONS")) {
      options += given;
    }
    setenv("REX_METAL_OPTIONS", options.c_str(), 1);
  }
  for (const GraphicsOption& option : kGraphicsOptions) {
    if (const Choice* choice = SavedChoice(option)) {
      arguments.emplace_back(std::string("--") + option.setting + "=" + choice->value);
      if (option.pairedSetting) {
        arguments.emplace_back(std::string("--") + option.pairedSetting + "=" + choice->value);
      }
    }
  }
}

namespace {
UILabel* RestartTag(NSString* text) {
  UILabel* tag = [UILabel new];
  tag.text = text;
  tag.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
  tag.textColor = UIColor.systemOrangeColor;
  tag.numberOfLines = 0;
  return tag;
}

NSString* const kRestartText = @"↻ มีผลเมื่อเปิดเกมใหม่";

// With restart, the row says that a change waits for the game's next start.
void AddSettingRow(UIStackView* rows, NSString* title, UIControl* control, bool restart = false) {
  UILabel* label = [UILabel new];
  label.text = title;
  label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
  label.textColor = UIColor.labelColor;
  label.numberOfLines = 0;
  [control setContentCompressionResistancePriority:UILayoutPriorityRequired
                                            forAxis:UILayoutConstraintAxisHorizontal];
  UIStackView* texts = [[UIStackView alloc] initWithArrangedSubviews:@[label]];
  texts.axis = UILayoutConstraintAxisVertical;
  if (restart) {
    [texts addArrangedSubview:RestartTag(kRestartText)];
    control.accessibilityHint = kRestartText;
  }
  UIStackView* row = [[UIStackView alloc] initWithArrangedSubviews:@[texts, control]];
  row.spacing = 12;
  row.alignment = UIStackViewAlignmentCenter;
  [row.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
  [rows addArrangedSubview:row];
  control.accessibilityLabel = title;
}

// The choice of a tone and a slider for each part of it. `peek` is called with the row in use, to
// clear the rest of the panel off the picture, and with nil after.
void AddToneRows(UIStackView* rows, void (^peek)(UIView* row)) {
  // Found by tag, so that the controls' own actions do not keep them alive.
  constexpr NSInteger kSliderTag = 100;
  constexpr NSInteger kNumberTag = 200;
  constexpr NSInteger kPresetTag = 300;
  constexpr NSInteger kNameTag = 400;
  __weak UIStackView* weakRows = rows;

  UILabel* title = [UILabel new];
  title.text = @"โทนภาพ";
  title.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
  title.textColor = UIColor.labelColor;
  UILabel* name = [UILabel new];
  name.tag = kNameTag;
  name.font = title.font;
  name.textColor = UIColor.secondaryLabelColor;
  name.textAlignment = NSTextAlignmentRight;
  UIStackView* heading = [[UIStackView alloc] initWithArrangedSubviews:@[title, name]];
  [heading.heightAnchor constraintGreaterThanOrEqualToConstant:36].active = YES;
  [rows addArrangedSubview:heading];
  // Plain buttons, all in sight: a pull-down menu does not open over the running game.
  UIStackView* presets = [UIStackView new];
  presets.axis = UILayoutConstraintAxisVertical;
  presets.spacing = 8;
  [rows addArrangedSubview:presets];
  __weak UIView* weakPresets = presets;

  void (^show)(void) = ^{
    const ToneValues values = SavedTone();
    for (size_t i = 0; i < values.size(); ++i) {
      UISlider* slider = (UISlider*)[weakRows viewWithTag:kSliderTag + NSInteger(i)];
      UILabel* number = (UILabel*)[weakRows viewWithTag:kNumberTag + NSInteger(i)];
      if (!slider.isTracking) {
        slider.value = values[i];
      }
      slider.accessibilityValue = [NSString stringWithFormat:@"%d", values[i]];
      number.text = [NSString stringWithFormat:values[i] ? @"%+d" : @"%d", values[i]];
    }
    ((UILabel*)[weakRows viewWithTag:kNameTag]).text = ToneName(values);
    for (size_t i = 0; i < std::size(kTonePresets); ++i) {
      UIButton* button = (UIButton*)[weakRows viewWithTag:kPresetTag + NSInteger(i)];
      const bool chosen = kTonePresets[i].values == values;
      button.selected = chosen;
      button.backgroundColor = chosen ? UIColor.systemOrangeColor
                                      : [UIColor colorWithWhite:1 alpha:0.12];
    }
  };

  for (size_t i = 0; i < std::size(kToneParts); ++i) {
    const TonePart& part = kToneParts[i];
    UISlider* slider = [UISlider new];
    slider.tag = kSliderTag + NSInteger(i);
    slider.minimumValue = -100;
    slider.maximumValue = 100;
    [slider.widthAnchor constraintGreaterThanOrEqualToConstant:190].active = YES;
    UILabel* number = [UILabel new];
    number.tag = kNumberTag + NSInteger(i);
    number.font = [UIFont monospacedDigitSystemFontOfSize:14 weight:UIFontWeightRegular];
    number.textColor = UIColor.secondaryLabelColor;
    number.textAlignment = NSTextAlignmentRight;
    [number.widthAnchor constraintEqualToConstant:42].active = YES;
    AddSettingRow(rows, part.title, slider);
    UIStackView* row = (UIStackView*)rows.arrangedSubviews.lastObject;
    [row addArrangedSubview:number];
    __weak UIView* weakRow = row;
    NSString* preference = part.preference;
    [slider addAction:[UIAction actionWithHandler:^(UIAction* action) {
      // The middle is easy to come back to.
      const int value = int(std::lround(((UISlider*)action.sender).value));
      [NSUserDefaults.standardUserDefaults setInteger:std::abs(value) < 4 ? 0 : value
                                               forKey:preference];
      show();
      ApplyTone();
    }] forControlEvents:UIControlEventValueChanged];
    [slider addAction:[UIAction actionWithHandler:^(UIAction*) { peek(weakRow); }]
        forControlEvents:UIControlEventTouchDown];
    [slider addAction:[UIAction actionWithHandler:^(UIAction*) { peek(nil); }]
        forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside |
                         UIControlEventTouchCancel];
  }

  constexpr size_t kPresetsInRow = 4;
  UIStackView* line = nil;
  for (size_t i = 0; i < std::size(kTonePresets); ++i) {
    if (i % kPresetsInRow == 0) {
      line = [UIStackView new];
      line.distribution = UIStackViewDistributionFillEqually;
      line.spacing = 8;
      [presets addArrangedSubview:line];
    }
    UIButton* button = [UIButton buttonWithType:UIButtonTypeCustom];
    button.tag = kPresetTag + NSInteger(i);
    button.layer.cornerRadius = 10;
    button.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    button.titleLabel.adjustsFontSizeToFitWidth = YES;
    [button setTitle:kTonePresets[i].title forState:UIControlStateNormal];
    [button setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    [button setTitleColor:UIColor.blackColor forState:UIControlStateSelected];
    [button.heightAnchor constraintEqualToConstant:40].active = YES;
    [button addAction:[UIAction actionWithHandler:^(UIAction*) {
      SaveTone(kTonePresets[i].values);
      show();
      ApplyTone();
      peek(weakPresets);
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1500 * NSEC_PER_MSEC),
                     dispatch_get_main_queue(), ^{ peek(nil); });
    }] forControlEvents:UIControlEventTouchUpInside];
    [line addArrangedSubview:button];
  }
  while (line.arrangedSubviews.count < kPresetsInRow) {
    [line addArrangedSubview:[UIView new]];
  }
  show();
}

UISegmentedControl* GraphicsControl(const GraphicsOption& option, std::string_view selected,
                                    BOOL beforeLaunch) {
  NSMutableArray<NSString*>* labels = [NSMutableArray array];
  NSInteger selection = UISegmentedControlNoSegment;
  for (const Choice& choice : option.choices) {
    if (selected == choice.value) {
      selection = labels.count;
    }
    [labels addObject:[NSString stringWithUTF8String:choice.title]];
  }
  UISegmentedControl* segments = [[UISegmentedControl alloc] initWithItems:labels];
  segments.selectedSegmentIndex = selection;
  [segments addAction:[UIAction actionWithHandler:^(UIAction* action) {
    auto* control = (UISegmentedControl*)action.sender;
    const auto index = control.selectedSegmentIndex;
    if (index == UISegmentedControlNoSegment || static_cast<size_t>(index) >= option.choices.size()) {
      return;
    }
    const Choice& choice = option.choices[index];
    auto& registry = rex::GetSettingsRegistry();
    if (beforeLaunch || option.restart || registry.SetText(option.setting, choice.value)) {
      [NSUserDefaults.standardUserDefaults setObject:[NSString stringWithUTF8String:choice.value]
                                             forKey:SettingKey(option)];
      return;
    }
    const auto setting = registry.Find(option.setting);
    const std::string active = setting ? (*setting)->GetText() : "";
    const auto match = std::ranges::find_if(option.choices,
        [&active](const Choice& item) { return active == item.value; });
    control.selectedSegmentIndex = match == option.choices.end()
        ? UISegmentedControlNoSegment : std::distance(option.choices.begin(), match);
  }] forControlEvents:UIControlEventValueChanged];
  return segments;
}
}  // namespace

UIView* CreateGameSettingsPanel(BOOL beforeLaunch, BOOL showHUD,
                                void (^setHUDVisible)(BOOL), void (^close)(void)) {
  UIView* backdrop = [UIView new];
  backdrop.backgroundColor = [UIColor colorWithWhite:0 alpha:0.55];
  backdrop.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
  backdrop.accessibilityViewIsModal = YES;

  UIView* card = [UIView new];
  card.translatesAutoresizingMaskIntoConstraints = NO;
  card.layer.cornerRadius = 28;
  if (beforeLaunch) {
    UIVisualEffectView* glass = GlassPane(28, [UIColor colorWithWhite:0.04 alpha:0.7]);
    glass.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [card addSubview:glass];
  } else {
    // Glass over the running game would take time from its own drawing.
    card.backgroundColor = [UIColor colorWithWhite:0.085 alpha:0.98];
  }
  [backdrop addSubview:card];

  UILabel* title = [UILabel new];
  title.text = @"ตั้งค่า";
  title.font = [UIFont preferredFontForTextStyle:UIFontTextStyleTitle2];
  title.accessibilityTraits |= UIAccessibilityTraitHeader;
  UIButton* done = [UIButton systemButtonWithImage:[UIImage systemImageNamed:@"xmark"]
                                  target:nil action:nullptr];
  done.accessibilityLabel = @"ปิดหน้าตั้งค่า";
  [done addAction:[UIAction actionWithHandler:^(UIAction*) { close(); }]
      forControlEvents:UIControlEventTouchUpInside];
  UIStackView* header = [[UIStackView alloc] initWithArrangedSubviews:@[title, done]];
  header.translatesAutoresizingMaskIntoConstraints = NO;
  header.alignment = UIStackViewAlignmentCenter;
  [card addSubview:header];

  UIScrollView* scroll = [UIScrollView new];
  scroll.translatesAutoresizingMaskIntoConstraints = NO;
  [card addSubview:scroll];
  UIStackView* rows = [UIStackView new];
  rows.translatesAutoresizingMaskIntoConstraints = NO;
  rows.axis = UILayoutConstraintAxisVertical;
  rows.spacing = 5;
  [scroll addSubview:rows];

  const auto safe = backdrop.safeAreaLayoutGuide;
  NSLayoutConstraint* fitWidth = [card.widthAnchor constraintEqualToAnchor:safe.widthAnchor constant:-28];
  NSLayoutConstraint* fitHeight = [card.heightAnchor constraintEqualToAnchor:safe.heightAnchor constant:-28];
  fitWidth.priority = UILayoutPriorityDefaultHigh;
  fitHeight.priority = UILayoutPriorityDefaultHigh;
  [NSLayoutConstraint activateConstraints:@[
    [card.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
    [card.centerYAnchor constraintEqualToAnchor:safe.centerYAnchor],
    [card.widthAnchor constraintLessThanOrEqualToConstant:520],
    [card.heightAnchor constraintLessThanOrEqualToConstant:472],
    [card.widthAnchor constraintLessThanOrEqualToAnchor:safe.widthAnchor constant:-28],
    [card.heightAnchor constraintLessThanOrEqualToAnchor:safe.heightAnchor constant:-28],
    fitWidth, fitHeight,
    [header.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:18],
    [header.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-12],
    [header.topAnchor constraintEqualToAnchor:card.topAnchor constant:8],
    [done.widthAnchor constraintEqualToConstant:44],
    [done.heightAnchor constraintEqualToConstant:44],
    [scroll.leadingAnchor constraintEqualToAnchor:header.leadingAnchor],
    [scroll.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-18],
    [scroll.topAnchor constraintEqualToAnchor:header.bottomAnchor],
    [scroll.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-12],
    [rows.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor],
    [rows.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor],
    [rows.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor],
    [rows.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor],
    [rows.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor],
  ]];

  [rows addArrangedSubview:RestartTag(
      beforeLaunch ? @"ตั้งก่อนกดเล่น มีผลทุกข้อ ข้อที่มีป้าย ↻ ถ้าเปลี่ยนระหว่างเล่นต้องเปิดเกมใหม่"
                   : @"ทุกข้อมีผลทันที ยกเว้นข้อที่มีป้าย ↻ ต้องปิดเกมแล้วเปิดใหม่")];
  UISwitch* hud = [UISwitch new];
  hud.on = showHUD;
  [hud addAction:[UIAction actionWithHandler:^(UIAction* action) {
    setHUDVisible(((UISwitch*)action.sender).isOn);
  }] forControlEvents:UIControlEventValueChanged];
  AddSettingRow(rows, @"แสดง HUD (FPS แรม แบต อุณหภูมิ)", hud);
  AddSettingRow(rows, @"แสดงรูปความเจ็บของนักมวยปล้ำ", BodyStatusControl());
  const bool metal = UsesMetalDriver();
  if (metal) {
    // While playing, what has to be reached quickly comes first.
    [rows addArrangedSubview:beforeLaunch ? RecommendedSettingsRow(close) : CreateFrameCaptureRow()];
    AddSettingRow(rows, @"ความละเอียดภาพ", PictureQualityControl());
    [rows addArrangedSubview:PictureQualityHelp()];
    AddSettingRow(rows, @"ความคมของภาพ (1080p และเต็มจอ)", LevelControl(kSharpness));
    __weak UIView* weakBackdrop = backdrop;
    __weak UIView* weakCard = card;
    __weak UIView* weakHeader = header;
    __weak UIStackView* weakRows = rows;
    UIColor* const dim = backdrop.backgroundColor;
    UIColor* const fill = card.backgroundColor;
    AddToneRows(rows, ^(UIView* used) {
      if (beforeLaunch) {
        return;  // No game behind the panel to look at.
      }
      weakBackdrop.backgroundColor = used ? UIColor.clearColor : dim;
      weakCard.backgroundColor = used ? UIColor.clearColor : fill;
      weakHeader.alpha = used ? 0 : 1;
      for (UIView* row in weakRows.arrangedSubviews) {
        row.alpha = used && row != used ? 0 : 1;
      }
    });
    AddSettingRow(rows, @"ลบรอยหยัก (FXAA)", FxaaControl());
    AddSettingRow(rows, @"ลดภาพเองเมื่อเครื่องร้อน (เย็นลงแล้วคืนให้)", HeatSaverControl());
    AddSettingRow(rows, @"ลบรอยหยักแบบละเอียด (MSAA ของเกม กินแรงมาก)", MultisamplingControl());
  }
  AddSettingRow(rows, @"ความเข้มของเงา", LevelControl(kShadowStrength));
  AddSettingRow(rows, @"ขอบเงา", LevelControl(kShadowEdge));
  AddSettingRow(rows, @"ผู้ชมในสนาม", LevelControl(kCrowd));
  AddSettingRow(rows, @"การพลิ้วของเส้นผม", LevelControl(kHair));
  AddSettingRow(rows, @"เลือดออก (ต้องเปิดเลือดในเกมด้วย)", LevelControl(kBlood));
  if (metal) {
    AddSettingRow(rows, @"เลือดหยดบนพื้นเวที", MatBloodControl());
  }
  auto& registry = rex::GetSettingsRegistry();
  for (const GraphicsOption& option : kGraphicsOptions) {
    if (metal && !option.metal) {
      continue;
    }
    const Choice* saved = beforeLaunch || option.restart ? SavedChoice(option) : nullptr;
    std::string selected;
    if (beforeLaunch) {
      if (!option.initial) {
        continue;
      }
      selected = saved ? saved->value : option.initial;
    } else {
      const auto setting = registry.Find(option.setting);
      if (!setting) {
        continue;
      }
      selected = saved ? saved->value : (*setting)->GetText();
    }
    NSString* title = [NSString stringWithUTF8String:option.title];
    AddSettingRow(rows, title, GraphicsControl(option, selected, beforeLaunch), option.restart);
  }

  if (metal && beforeLaunch) {
    AddSettingRow(rows, @"ใช้ไฟล์ Mods", ModsControl(), true);
    [rows addArrangedSubview:ModsHelp()];
    for (NSString* name in ModNames()) {
      AddSettingRow(rows, [@"มอด: " stringByAppendingString:name], ModControl(name), true);
    }
  }
  AddSettingRow(rows, @"สร้างเชเดอร์เบื้องหลัง",
                background_shaders::Control(wwe2k17::kBackgroundByDefault), true);
  if (!beforeLaunch) {
    [rows addArrangedSubview:background_shaders::Help()];
  }

  [rows addArrangedSubview:CreateShaderStoreRow()];
  return backdrop;
}
