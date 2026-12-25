#import "mods.h"

#import "app_log.h"

#include <cstdlib>

namespace {
NSString* const kModsOff = @"ModsOff";
NSString* const kDumpTextures = @"DumpTextures";

NSString* const kNote =
    @"โฟลเดอร์ Mods ของ WWE 2K17\n"
     "\n"
     "textures   ใส่ภาพที่จะใช้แทนพื้นผิวของเกม แยกเป็นโฟลเดอร์ย่อยได้\n"
     "dump       พื้นผิวเดิมที่แอปดึงออกมาจากเกม\n"
     "\n"
     "วิธีทำ\n"
     "1. เปิด \"ดึงพื้นผิวของเกม\" ในหน้าตั้งค่าของแอป แล้วเล่นฉากที่อยากแก้\n"
     "2. หาภาพในโฟลเดอร์ dump แล้วนำไปแก้หรือขยายให้คมขึ้น\n"
     "3. บันทึกลงโฟลเดอร์ textures โดยให้ชื่อไฟล์ขึ้นต้นด้วยรหัส 16 ตัวเดิม\n"
     "4. ปิด \"ดึงพื้นผิวของเกม\" แล้วเปิดเกมใหม่\n"
     "\n"
     "ใช้ได้กับ PNG, JPG, TGA และ DDS (ยกเว้น BC7) ขนาดไม่เกิน 4096x4096\n"
     "ภาพที่มีส่วนโปร่งใสต้องเป็น PNG, TGA หรือ DDS เพราะเกมใช้ส่วนนั้นเก็บข้อมูลอื่นด้วย\n"
     "ภาพใหญ่ใช้ RAM มาก แนะนำไม่เกิน 2 เท่าของภาพเดิม\n";

UISwitch* PreferenceSwitch(NSString* key, BOOL inverted) {
  UISwitch* control = [UISwitch new];
  control.on = [NSUserDefaults.standardUserDefaults boolForKey:key] != inverted;
  [control addAction:[UIAction actionWithHandler:^(UIAction* action) {
    [NSUserDefaults.standardUserDefaults setBool:((UISwitch*)action.sender).isOn != inverted
                                          forKey:key];
  }] forControlEvents:UIControlEventValueChanged];
  return control;
}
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
  [kNote writeToURL:[folder URLByAppendingPathComponent:@"อ่านก่อน.txt"]
         atomically:YES
           encoding:NSUTF8StringEncoding
              error:nil];
  NSUserDefaults* preferences = NSUserDefaults.standardUserDefaults;
  if (![preferences boolForKey:kModsOff]) {
    setenv("REX_METAL_MODS", textures.fileSystemRepresentation, 1);
  }
  if ([preferences boolForKey:kDumpTextures]) {
    NSURL* dump = [folder URLByAppendingPathComponent:@"dump" isDirectory:YES];
    setenv("REX_METAL_DUMP", dump.fileSystemRepresentation, 1);
  }
}

UISwitch* ModsControl() { return PreferenceSwitch(kModsOff, YES); }

UISwitch* TextureDumpControl() { return PreferenceSwitch(kDumpTextures, NO); }

UILabel* ModsHelp() {
  UILabel* label = [UILabel new];
  label.text = @"ใส่ภาพในโฟลเดอร์ Mods/textures ในแอปไฟล์ วิธีทำอยู่ในไฟล์ \"อ่านก่อน\" การดึงพื้นผิวทำให้เกมช้าลงและกินที่เก็บ ใช้เสร็จแล้วควรปิด";
  label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
  label.textColor = UIColor.secondaryLabelColor;
  label.numberOfLines = 0;
  return label;
}
