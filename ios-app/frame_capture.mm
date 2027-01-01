#import "frame_capture.h"

#include "app_log.h"
#include "metal_functions.h"

namespace {
constexpr int64_t kCheckInterval = NSEC_PER_SEC / 2;
// Half seconds: how long the recording may take, and how long it has to stay the same to be done.
constexpr int kLongestWait = 60;
constexpr int kSettled = 4;

UIViewController* Presenter(UIView* view) {
  UIViewController* controller = view.window.rootViewController;
  while (controller.presentedViewController) {
    controller = controller.presentedViewController;
  }
  return controller;
}

unsigned long long FolderSize(NSURL* folder) {
  NSFileManager* files = NSFileManager.defaultManager;
  unsigned long long size = 0;
  for (NSURL* file in [files contentsOfDirectoryAtURL:folder includingPropertiesForKeys:nil options:0
                                                error:nil]) {
    size += [files attributesOfItemAtPath:file.path error:nil].fileSize;
  }
  return size;
}

// The folder as one zip file, or nil.
NSURL* Zipped(NSURL* folder) {
  NSURL* zip = [folder URLByAppendingPathExtension:@"zip"];
  NSFileManager* files = NSFileManager.defaultManager;
  [files removeItemAtURL:zip error:nil];
  __block BOOL copied = NO;
  [[NSFileCoordinator new] coordinateReadingItemAtURL:folder
                                              options:NSFileCoordinatorReadingForUploading
                                                error:nil
                                           byAccessor:^(NSURL* made) {
    copied = [files copyItemAtURL:made toURL:zip error:nil];
  }];
  [files removeItemAtURL:folder error:nil];
  return copied ? zip : nil;
}

// Calls `done` on the main thread once the files in the folder have stopped growing.
void WaitForFiles(NSURL* folder, unsigned long long last, int same, int left, void (^done)(BOOL)) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kCheckInterval), dispatch_get_main_queue(), ^{
    const unsigned long long size = FolderSize(folder);
    const int unchanged = size && size == last ? same + 1 : 0;
    if (unchanged >= kSettled || left == 0) {
      done(size != 0);
    } else {
      WaitForFiles(folder, size, unchanged, left - 1, done);
    }
  });
}

void Capture(UIButton* button, UILabel* status) {
  const auto capture = MetalFunction<bool (*)(const char*)>("RexMetalCaptureFrame");
  NSURL* folder = [[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES]
      URLByAppendingPathComponent:@"wwe2k17-frame" isDirectory:YES];
  NSFileManager* files = NSFileManager.defaultManager;
  [files removeItemAtURL:folder error:nil];
  [files createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:nil];
  if (!capture || !capture(folder.fileSystemRepresentation)) {
    status.text = @"เก็บไม่ได้ เกมยังไม่เริ่ม";
    return;
  }
  button.enabled = NO;
  status.text = @"กำลังเก็บเฟรมนี้ เกมจะค้างสักครู่…";
  WaitForFiles(folder, 0, 0, kLongestWait, ^(BOOL found) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
      NSURL* zip = found ? Zipped(folder) : nil;
      const double megabytes =
          [files attributesOfItemAtPath:zip.path ?: @"" error:nil].fileSize / 1024.0 / 1024.0;
      AppLog(@"frame capture: %@, %.1f MB", zip ? @"done" : @"failed", megabytes);
      dispatch_async(dispatch_get_main_queue(), ^{
        button.enabled = YES;
        if (!zip) {
          status.text = @"เก็บไม่สำเร็จ ลองใหม่อีกครั้ง";
          return;
        }
        status.text = [NSString stringWithFormat:@"เก็บแล้ว %.0f MB", megabytes];
        UIActivityViewController* sheet =
            [[UIActivityViewController alloc] initWithActivityItems:@[zip] applicationActivities:nil];
        sheet.popoverPresentationController.sourceView = button;
        sheet.popoverPresentationController.sourceRect = button.bounds;
        // Nowhere to show it once the settings are closed.
        [Presenter(button) presentViewController:sheet animated:YES completion:nil];
      });
    });
  });
}
}  // namespace

UIView* CreateFrameCaptureRow(void) {
  UILabel* title = [UILabel new];
  title.text = @"เก็บข้อมูลเฟรมภาพ";
  title.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
  title.textColor = UIColor.labelColor;
  UILabel* status = [UILabel new];
  status.text = @"กดตอนเห็นภาพผิดปกติ แล้วส่งไฟล์ให้ผู้พัฒนา";
  status.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
  status.textColor = UIColor.secondaryLabelColor;
  status.numberOfLines = 0;
  UIStackView* labels = [[UIStackView alloc] initWithArrangedSubviews:@[title, status]];
  labels.axis = UILayoutConstraintAxisVertical;
  labels.spacing = 2;

  UIButton* button = [UIButton buttonWithType:UIButtonTypeSystem];
  [button setTitle:@"เก็บเฟรมนี้" forState:UIControlStateNormal];
  [button setContentCompressionResistancePriority:UILayoutPriorityRequired
                                          forAxis:UILayoutConstraintAxisHorizontal];
  __weak UIButton* weakButton = button;
  __weak UILabel* weakStatus = status;
  [button addAction:[UIAction actionWithHandler:^(UIAction*) { Capture(weakButton, weakStatus); }]
      forControlEvents:UIControlEventTouchUpInside];

  UIStackView* row = [[UIStackView alloc] initWithArrangedSubviews:@[labels, button]];
  row.spacing = 12;
  row.alignment = UIStackViewAlignmentCenter;
  [row.heightAnchor constraintGreaterThanOrEqualToConstant:52].active = YES;
  return row;
}
