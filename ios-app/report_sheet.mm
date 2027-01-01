#import "report_sheet.h"

#import <PhotosUI/PhotosUI.h>

#include "glass.h"
#include "reports.h"

@interface ReportSheet () <PHPickerViewControllerDelegate, UITextViewDelegate>
@end

@implementation ReportSheet {
  NSArray<NSURL*>* _logs;
  BOOL _crashed;
  NSMutableArray<NSData*>* _pictures;
  UITextView* _text;
  UILabel* _hint;
  UILabel* _status;
  UIStackView* _thumbnails;
  UIButton* _attach;
  UIButton* _send;
  UIButton* _close;
}

- (instancetype)initWithLogs:(NSArray<NSURL*>*)logs crashed:(BOOL)crashed {
  if (self = [super initWithNibName:nil bundle:nil]) {
    _logs = logs;
    _crashed = crashed;
    _pictures = [NSMutableArray array];
    self.modalPresentationStyle = UIModalPresentationOverFullScreen;
    self.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
  }
  return self;
}

- (void)viewDidLoad {
  [super viewDidLoad];
  self.view.backgroundColor = [UIColor colorWithWhite:0 alpha:0.6];
  UIVisualEffectView* card = GlassPane(28, [UIColor colorWithWhite:0.04 alpha:0.7]);
  card.translatesAutoresizingMaskIntoConstraints = NO;
  [self.view addSubview:card];

  UILabel* title = [UILabel new];
  title.text = _crashed ? @"เกมปิดไปกลางคัน แจ้งบัคไหม" : @"แจ้งบัค";
  title.font = [UIFont systemFontOfSize:18 weight:UIFontWeightBold];
  title.textColor = UIColor.whiteColor;
  title.textAlignment = NSTextAlignmentCenter;
  title.adjustsFontSizeToFitWidth = YES;
  _close = GlassCapsule(@"ปิด", false, self, @selector(close));
  _send = GlassCapsule(@"ส่ง", true, self, @selector(send));
  UIStackView* top = [[UIStackView alloc] initWithArrangedSubviews:@[_close, title, _send]];
  top.spacing = 12;

  // The text takes the height the keyboard leaves.
  _text = [UITextView new];
  _text.delegate = self;
  _text.font = [UIFont systemFontOfSize:16];
  _text.textColor = UIColor.whiteColor;
  _text.backgroundColor = [UIColor colorWithWhite:1 alpha:0.08];
  _text.layer.cornerRadius = 16;
  _text.textContainerInset = UIEdgeInsetsMake(10, 10, 10, 10);
  _text.keyboardAppearance = UIKeyboardAppearanceDark;
  _hint = [UILabel new];
  _hint.translatesAutoresizingMaskIntoConstraints = NO;
  _hint.text = @"เกิดอะไรขึ้น ทำอะไรอยู่ตอนนั้น";
  _hint.font = _text.font;
  _hint.textColor = [UIColor colorWithWhite:1 alpha:0.45];
  [_text addSubview:_hint];

  _attach = GlassCapsule(@"แนบรูป", false, self, @selector(attach));
  _thumbnails = [UIStackView new];
  _thumbnails.spacing = 6;
  _thumbnails.distribution = UIStackViewDistributionFillEqually;
  _status = [UILabel new];
  _status.text = @"ส่ง log รุ่นเครื่อง และเวอร์ชัน iOS ไปด้วย";
  _status.font = [UIFont systemFontOfSize:12];
  _status.textColor = [UIColor colorWithWhite:1 alpha:0.7];
  _status.numberOfLines = 0;
  // Gives way first when the keyboard is up.
  [_status setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                           forAxis:UILayoutConstraintAxisVertical];
  UIStackView* side = [[UIStackView alloc] initWithArrangedSubviews:@[_attach, _thumbnails, _status, [UIView new]]];
  side.axis = UILayoutConstraintAxisVertical;
  side.spacing = 8;
  UIStackView* middle = [[UIStackView alloc] initWithArrangedSubviews:@[_text, side]];
  middle.spacing = 12;

  UIStackView* rows = [[UIStackView alloc] initWithArrangedSubviews:@[top, middle]];
  rows.translatesAutoresizingMaskIntoConstraints = NO;
  rows.axis = UILayoutConstraintAxisVertical;
  rows.spacing = 10;
  [card.contentView addSubview:rows];

  UILayoutGuide* safe = self.view.safeAreaLayoutGuide;
  UIView* content = card.contentView;
  NSLayoutConstraint* tall = [card.heightAnchor constraintEqualToConstant:300];
  tall.priority = UILayoutPriorityDefaultHigh;
  NSLayoutConstraint* wide = [card.widthAnchor constraintEqualToConstant:620];
  wide.priority = UILayoutPriorityRequired - 1;
  [NSLayoutConstraint activateConstraints:@[
    [card.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:12],
    [card.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
    [card.widthAnchor constraintLessThanOrEqualToAnchor:safe.widthAnchor constant:-16],
    [card.bottomAnchor constraintLessThanOrEqualToAnchor:self.view.keyboardLayoutGuide.topAnchor constant:-8],
    tall, wide,
    [rows.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:14],
    [rows.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-14],
    [rows.topAnchor constraintEqualToAnchor:content.topAnchor constant:12],
    [rows.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-14],
    [top.heightAnchor constraintEqualToConstant:38],
    [_close.widthAnchor constraintEqualToConstant:80],
    [_send.widthAnchor constraintEqualToConstant:80],
    [side.widthAnchor constraintEqualToConstant:170],
    [_attach.heightAnchor constraintEqualToConstant:38],
    [_hint.leadingAnchor constraintEqualToAnchor:_text.leadingAnchor constant:15],
    [_hint.topAnchor constraintEqualToAnchor:_text.topAnchor constant:10],
  ]];
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
  return UIInterfaceOrientationMaskLandscape;
}

- (BOOL)prefersStatusBarHidden {
  return YES;
}

- (void)textViewDidChange:(UITextView*)textView {
  _hint.hidden = textView.text.length > 0;
}

- (void)attach {
  // iOS shows the album itself and hands over only the picked pictures, so this needs no permission.
  PHPickerConfiguration* configuration = [PHPickerConfiguration new];
  configuration.filter = PHPickerFilter.imagesFilter;
  configuration.selectionLimit = NSInteger(kReportPictures - _pictures.count);
  PHPickerViewController* picker = [[PHPickerViewController alloc] initWithConfiguration:configuration];
  picker.delegate = self;
  [self presentViewController:picker animated:YES completion:nil];
}

- (void)picker:(PHPickerViewController*)picker didFinishPicking:(NSArray<PHPickerResult*>*)results {
  [picker dismissViewControllerAnimated:YES completion:nil];
  for (PHPickerResult* result in results) {
    if (![result.itemProvider canLoadObjectOfClass:UIImage.class]) {
      [self say:@"เปิดรูปที่เลือกไม่ได้"];
      continue;
    }
    [result.itemProvider loadObjectOfClass:UIImage.class
                         completionHandler:^(id<NSItemProviderReading> picture, NSError*) {
      NSData* data = picture ? ReportPicture((UIImage*)picture) : nil;
      dispatch_async(dispatch_get_main_queue(), ^{ [self add:data]; });
    }];
  }
}

- (void)add:(NSData*)picture {
  if (!picture) {
    [self say:@"เปิดรูปที่เลือกไม่ได้"];
    return;
  }
  if (_pictures.count == kReportPictures) {
    return;
  }
  [_pictures addObject:picture];
  [self showPictures];
}

- (void)showPictures {
  for (UIView* old in _thumbnails.arrangedSubviews) {
    [old removeFromSuperview];
  }
  for (NSUInteger i = 0; i < _pictures.count; ++i) {
    UIButton* thumbnail = [UIButton buttonWithType:UIButtonTypeCustom];
    [thumbnail setImage:[UIImage imageWithData:_pictures[i]] forState:UIControlStateNormal];
    thumbnail.imageView.contentMode = UIViewContentModeScaleAspectFill;
    thumbnail.layer.cornerRadius = 10;
    thumbnail.clipsToBounds = YES;
    thumbnail.tag = NSInteger(i);
    thumbnail.accessibilityLabel = @"เอารูปออก";
    [thumbnail addTarget:self action:@selector(removePicture:) forControlEvents:UIControlEventTouchUpInside];
    NSLayoutConstraint* height = [thumbnail.heightAnchor constraintEqualToConstant:44];
    // Smaller while the keyboard is up.
    height.priority = UILayoutPriorityDefaultLow + 1;
    height.active = YES;
    [_thumbnails addArrangedSubview:thumbnail];
  }
  _attach.enabled = _pictures.count < kReportPictures;
  if (_pictures.count > 0) {
    [self say:@"แตะรูปเพื่อเอาออก"];
  }
}

- (void)removePicture:(UIButton*)thumbnail {
  [_pictures removeObjectAtIndex:NSUInteger(thumbnail.tag)];
  [self showPictures];
}

- (void)say:(NSString*)text {
  _status.text = text;
}

- (void)setBusy:(BOOL)busy {
  for (UIControl* control in @[_send, _close, _attach]) {
    control.enabled = !busy;
  }
  _attach.enabled = !busy && _pictures.count < kReportPictures;
  _thumbnails.userInteractionEnabled = !busy;
  _text.editable = !busy;
}

- (void)send {
  [self.view endEditing:YES];
  [self setBusy:YES];
  [self say:@"กำลังส่ง…"];
  SendReport(_text.text, _pictures, _crashed, _logs, ^(ReportResult result, NSInteger number) {
    [self setBusy:NO];
    switch (result) {
      case ReportResult::kSent:
        [self thank:number];
        break;
      case ReportResult::kTooSoon:
        [self say:@"เพิ่งส่งไปเมื่อกี้ รอ 1 นาทีแล้วกดส่งใหม่"];
        break;
      case ReportResult::kFailed:
        [self say:@"ส่งไม่สำเร็จ"];
        [self offerToShareLogs];
        break;
    }
  });
}

- (void)thank:(NSInteger)number {
  UIAlertController* alert = [UIAlertController
      alertControllerWithTitle:@"ส่งถึงผู้พัฒนาแล้ว ขอบคุณครับ"
                       message:[NSString stringWithFormat:@"รายงานเลขที่ %ld", long(number)]
                preferredStyle:UIAlertControllerStyleAlert];
  [alert addAction:[UIAlertAction actionWithTitle:@"ตกลง" style:UIAlertActionStyleDefault
                                          handler:^(UIAlertAction*) { [self close]; }]];
  [self presentViewController:alert animated:YES completion:nil];
}

- (void)offerToShareLogs {
  UIAlertController* alert = [UIAlertController
      alertControllerWithTitle:@"ส่งไม่สำเร็จ"
                       message:@"ตรวจอินเทอร์เน็ตแล้วกดส่งใหม่ หรือส่งไฟล์ log ทางแอปอื่น"
                preferredStyle:UIAlertControllerStyleAlert];
  [alert addAction:[UIAlertAction actionWithTitle:@"ปิด" style:UIAlertActionStyleCancel handler:nil]];
  [alert addAction:[UIAlertAction actionWithTitle:@"ส่งไฟล์เอง" style:UIAlertActionStyleDefault
                                          handler:^(UIAlertAction*) { [self shareLogs]; }]];
  [self presentViewController:alert animated:YES completion:nil];
}

- (void)shareLogs {
  UIActivityViewController* sheet =
      [[UIActivityViewController alloc] initWithActivityItems:_logs applicationActivities:nil];
  sheet.popoverPresentationController.sourceView = _send;
  sheet.popoverPresentationController.sourceRect = _send.bounds;
  [self presentViewController:sheet animated:YES completion:nil];
}

- (void)close {
  [self dismissViewControllerAnimated:YES completion:nil];
}

@end
