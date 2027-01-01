#import "support_sheet.h"

#include "glass.h"

namespace {
// Fetched when asked for, so that the developer can change it without a new build. The same picture
// serves the developer's other games.
NSString* const kPicture =
    @"https://github.com/jamesmith97/pes2018-ios/releases/download/Patch-thai/donate-qr.jpg";

// The last one fetched, for a phone that is offline.
NSURL* Kept() {
  NSURL* caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory
                                                      inDomains:NSUserDomainMask].firstObject;
  return [caches URLByAppendingPathComponent:@"support-qr.jpg"];
}
}  // namespace

@implementation SupportSheet {
  UIImageView* _picture;
  UILabel* _note;
  UIButton* _save;
}

- (instancetype)init {
  if (self = [super initWithNibName:nil bundle:nil]) {
    self.modalPresentationStyle = UIModalPresentationOverFullScreen;
    self.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
  }
  return self;
}

- (void)viewDidLoad {
  [super viewDidLoad];
  self.view.backgroundColor = [UIColor colorWithWhite:0 alpha:0.6];
  UIControl* outside = [[UIControl alloc] initWithFrame:self.view.bounds];
  outside.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  [outside addTarget:self action:@selector(close) forControlEvents:UIControlEventTouchUpInside];
  [self.view addSubview:outside];

  UIVisualEffectView* card = GlassPane(28, [UIColor colorWithWhite:0.04 alpha:0.7]);
  card.translatesAutoresizingMaskIntoConstraints = NO;
  [self.view addSubview:card];

  _picture = [UIImageView new];
  _picture.translatesAutoresizingMaskIntoConstraints = NO;
  _picture.contentMode = UIViewContentModeScaleAspectFit;
  _picture.backgroundColor = UIColor.whiteColor;
  _picture.layer.cornerRadius = 18;
  _picture.clipsToBounds = YES;
  _picture.isAccessibilityElement = YES;
  _picture.accessibilityLabel = @"QR พร้อมเพย์";
  [card.contentView addSubview:_picture];

  UILabel* title = [UILabel new];
  title.text = @"ขอบคุณที่สนับสนุนครับ ❤️";
  title.font = [UIFont systemFontOfSize:20 weight:UIFontWeightBold];
  title.textColor = UIColor.whiteColor;
  title.adjustsFontSizeToFitWidth = YES;
  UILabel* credit = [UILabel new];
  credit.text = @"JPCPhone";
  credit.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
  credit.textColor = [UIColor colorWithRed:0.95 green:0.82 blue:0.54 alpha:1];
  _note = [UILabel new];
  _note.text = @"กำลังโหลด QR…";
  _note.font = [UIFont systemFontOfSize:13];
  _note.textColor = [UIColor colorWithWhite:1 alpha:0.75];
  _note.numberOfLines = 0;
  _save = GlassCapsule(@"บันทึกรูป QR", true, self, @selector(save));
  _save.enabled = NO;
  UIButton* close = GlassCapsule(@"ปิด", false, self, @selector(close));
  UIStackView* side = [[UIStackView alloc] initWithArrangedSubviews:@[title, credit, _note, _save, close]];
  side.translatesAutoresizingMaskIntoConstraints = NO;
  side.axis = UILayoutConstraintAxisVertical;
  side.spacing = 10;
  [side setCustomSpacing:2 afterView:title];
  [side setCustomSpacing:18 afterView:_note];
  [card.contentView addSubview:side];

  UILayoutGuide* safe = self.view.safeAreaLayoutGuide;
  UIView* content = card.contentView;
  NSLayoutConstraint* tall = [_picture.heightAnchor constraintEqualToConstant:320];
  tall.priority = UILayoutPriorityDefaultHigh;
  [NSLayoutConstraint activateConstraints:@[
    [card.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
    [card.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
    [card.heightAnchor constraintLessThanOrEqualToAnchor:safe.heightAnchor constant:-16],
    tall,
    [_picture.widthAnchor constraintEqualToAnchor:_picture.heightAnchor multiplier:933.0 / 864.0],
    [_picture.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:16],
    [_picture.topAnchor constraintEqualToAnchor:content.topAnchor constant:16],
    [_picture.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-16],
    [side.leadingAnchor constraintEqualToAnchor:_picture.trailingAnchor constant:20],
    [side.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-20],
    [side.centerYAnchor constraintEqualToAnchor:content.centerYAnchor],
    [side.widthAnchor constraintEqualToConstant:210],
    [_save.heightAnchor constraintEqualToConstant:44],
    [close.heightAnchor constraintEqualToConstant:44],
  ]];

  if (UIImage* kept = [UIImage imageWithContentsOfFile:Kept().path]) {
    [self show:kept];
  }
  [self fetch];
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
  return UIInterfaceOrientationMaskLandscape;
}

- (BOOL)prefersStatusBarHidden {
  return YES;
}

- (void)show:(UIImage*)picture {
  _picture.image = picture;
  _note.text = @"สแกนด้วยแอปธนาคารจากอีกเครื่อง หรือบันทึกรูปแล้วเลือกรูปในแอปธนาคาร";
  _save.enabled = YES;
}

- (void)fetch {
  NSURLRequest* request = [NSURLRequest requestWithURL:[NSURL URLWithString:kPicture]
                                           cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                       timeoutInterval:15];
  __weak SupportSheet* weakSelf = self;
  [[NSURLSession.sharedSession
      dataTaskWithRequest:request
        completionHandler:^(NSData* data, NSURLResponse*, NSError*) {
          // An error page is no picture.
          UIImage* picture = data ? [UIImage imageWithData:data] : nil;
          if (picture) {
            [data writeToURL:Kept() atomically:YES];
          }
          dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf fetched:picture]; });
        }] resume];
}

- (void)fetched:(UIImage*)picture {
  if (picture) {
    [self show:picture];
  } else if (!_picture.image) {
    _note.text = @"โหลด QR ไม่ได้ ต่ออินเทอร์เน็ตแล้วเปิดใหม่";
  }
}

- (void)save {
  UIImageWriteToSavedPhotosAlbum(_picture.image, self,
                                 @selector(image:didFinishSavingWithError:contextInfo:), nullptr);
}

- (void)image:(UIImage*)image didFinishSavingWithError:(NSError*)error contextInfo:(void*)context {
  _note.text = error ? @"บันทึกไม่ได้ อนุญาตให้แอปเพิ่มรูปในการตั้งค่าของ iPhone ก่อน"
                     : @"บันทึกลงอัลบั้มแล้ว เปิดแอปธนาคารแล้วเลือกรูปนี้ได้เลย";
}

- (void)close {
  [self dismissViewControllerAnimated:YES completion:nil];
}

@end
