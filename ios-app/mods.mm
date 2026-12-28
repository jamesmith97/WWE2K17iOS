#import "mods.h"

#import "app_log.h"

#include <chrono>
#include <cstdlib>
#include <filesystem>
#include <set>
#include <vector>

#include "mod_files.h"

namespace {
NSString* const kModsOff = @"ModsOff";
NSString* const kModNamesOff = @"ModNamesOff";  // the mods turned off one by one

NSURL* ModsFolder(NSURL* documents) {
  return [documents URLByAppendingPathComponent:@"Mods" isDirectory:YES];
}

NSArray<NSString*>* NamesOff() {
  return [NSUserDefaults.standardUserDefaults stringArrayForKey:kModNamesOff] ?: @[];
}

void LogFiles(NSString* what, const std::vector<std::string>& files) {
  constexpr size_t kMost = 10;
  for (size_t i = 0; i < files.size() && i < kMost; ++i) {
    AppLog(@"mods: %@: %s", what, files[i].c_str());
  }
  if (files.size() > kMost) {
    AppLog(@"mods: %@: %zu more", what, files.size() - kMost);
  }
}
}  // namespace

void ApplyMods(NSURL* documents) {
  NSURL* textures = [ModsFolder(documents) URLByAppendingPathComponent:@"textures" isDirectory:YES];
  NSError* error = nil;
  if (![NSFileManager.defaultManager createDirectoryAtURL:textures
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:&error]) {
    AppLog(@"cannot make the Mods folder: %@", error.localizedDescription);
    return;
  }
  if (![NSUserDefaults.standardUserDefaults boolForKey:kModsOff]) {
    setenv("REX_METAL_MODS", textures.fileSystemRepresentation, 1);
  }
}

std::string GameWithMods(NSURL* documents, const std::string& game) {
  std::error_code ec;
  if ([NSUserDefaults.standardUserDefaults boolForKey:kModsOff] ||
      !std::filesystem::is_directory(game, ec)) {
    return game;
  }
  const auto start = std::chrono::steady_clock::now();
  const std::filesystem::path mods = ModsFolder(documents).fileSystemRepresentation;
  std::set<std::string> off;
  for (NSString* name in NamesOff()) {
    off.insert(name.UTF8String);
  }
  const auto plan = mod_files::Match(mods, off, mod_files::Index(game));
  LogFiles(@"not a file of the game", plan.unknown);
  LogFiles(@"left out for a later mod's", plan.doubled);
  if (plan.files.empty()) {
    return game;
  }
  NSURL* caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory
                                                       inDomains:NSUserDomainMask].firstObject;
  const std::filesystem::path view =
      [caches URLByAppendingPathComponent:@"GameWithMods"].fileSystemRepresentation;
  if (!mod_files::Link(game, plan, view)) {
    AppLog(@"mods: cannot make the folder of links, so the game runs without its files replaced");
    return game;
  }
  for (const auto& [file, source] : plan.files) {
    AppLog(@"mods: %s from %s", file.c_str(), source.lexically_relative(mods).c_str());
  }
  const auto time = std::chrono::duration_cast<std::chrono::milliseconds>(
      std::chrono::steady_clock::now() - start);
  AppLog(@"mods: %zu of the game's files replaced, in %lld ms", plan.files.size(),
         (long long)time.count());
  return view.string();
}

UISwitch* ModsControl() {
  UISwitch* control = [UISwitch new];
  control.on = ![NSUserDefaults.standardUserDefaults boolForKey:kModsOff];
  [control addAction:[UIAction actionWithHandler:^(UIAction* action) {
    [NSUserDefaults.standardUserDefaults setBool:!((UISwitch*)action.sender).isOn forKey:kModsOff];
  }] forControlEvents:UIControlEventValueChanged];
  return control;
}

UILabel* ModsHelp() {
  UILabel* label = [UILabel new];
  label.text = @"วางโฟลเดอร์มอดไว้ใน Mods ในแอปไฟล์ ไฟล์เกมตัวเดิมไม่ถูกแก้ ส่วนภาพใส่ใน Mods/textures";
  label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
  label.textColor = UIColor.secondaryLabelColor;
  label.numberOfLines = 0;
  return label;
}

NSArray<NSString*>* ModNames() {
  NSURL* documents = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory
                                                          inDomains:NSUserDomainMask].firstObject;
  NSMutableArray<NSString*>* names = [NSMutableArray array];
  for (const std::string& name : mod_files::Names(ModsFolder(documents).fileSystemRepresentation)) {
    [names addObject:@(name.c_str())];
  }
  return names;
}

UISwitch* ModControl(NSString* name) {
  UISwitch* control = [UISwitch new];
  control.on = ![NamesOff() containsObject:name];
  [control addAction:[UIAction actionWithHandler:^(UIAction* action) {
    NSMutableArray<NSString*>* off = [NamesOff() mutableCopy];
    [off removeObject:name];
    if (!((UISwitch*)action.sender).isOn) {
      [off addObject:name];
    }
    [NSUserDefaults.standardUserDefaults setObject:off forKey:kModNamesOff];
  }] forControlEvents:UIControlEventValueChanged];
  return control;
}
