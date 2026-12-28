#import "mods.h"

#import "app_log.h"

#include <cstdlib>

namespace {
NSString* const kModsOff = @"ModsOff";
}  // namespace

void ApplyMods(NSURL* documents) {
  NSURL* folder = [documents URLByAppendingPathComponent:@"Mods" isDirectory:YES];
  NSURL* textures = [folder URLByAppendingPathComponent:@"textures" isDirectory:YES];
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
  label.text = @"ใส่ภาพในโฟลเดอร์ Mods/textures ในแอปไฟล์ แล้วเปิดเกมใหม่";
  label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
  label.textColor = UIColor.secondaryLabelColor;
  label.numberOfLines = 0;
  return label;
}
