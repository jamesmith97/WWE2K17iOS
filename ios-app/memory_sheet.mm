#import "memory_sheet.h"

#include <cmath>

#include "device_status.h"
#include "glass.h"

namespace {
UIColor* Gold() { return [UIColor colorWithRed:0.95 green:0.82 blue:0.54 alpha:1]; }

constexpr double kMegabyte = 1024.0 * 1024.0;
constexpr double kGigabyte = 1024.0 * kMegabyte;

NSString* Amount(double bytes) {
  return bytes < kGigabyte ? [NSString stringWithFormat:@"%.0f MB", bytes / kMegabyte]
                           : [NSString stringWithFormat:@"%.1f GB", bytes / kGigabyte];
}

// iOS leaves out what it keeps for itself, such as 5.5 of 6 GB. Phones are sold with whole ones.
NSString* PhoneMemory() {
  return [NSString stringWithFormat:@"%.0f GB",
                                    std::ceil(NSProcessInfo.processInfo.physicalMemory / kGigabyte)];
}

UILabel* Line(NSString* text, UIFont* font, UIColor* color) {
  UILabel* label = [UILabel new];
  label.text = text;
  label.font = font;
  label.textColor = color;
  label.numberOfLines = 0;
  return label;
}

UIStackView* Column(NSArray<UIView*>* views, CGFloat spacing) {
  UIStackView* column = [[UIStackView alloc] initWithArrangedSubviews:views];
  column.axis = UILayoutConstraintAxisVertical;
  column.spacing = spacing;
  return column;
}

UIView* Number(NSString* name, NSString* value) {
  UILabel* number = Line(value, [UIFont systemFontOfSize:20 weight:UIFontWeightBold], UIColor.whiteColor);
  UILabel* title = Line(name, [UIFont systemFontOfSize:12], [UIColor colorWithWhite:1 alpha:0.7]);
  for (UILabel* label in @[number, title]) {
    label.numberOfLines = 1;
    label.adjustsFontSizeToFitWidth = YES;
    label.minimumScaleFactor = 0.6;
  }
  number.textAlignment = title.textAlignment = NSTextAlignmentCenter;
  UIStackView* tile = Column(@[number, title], 2);
  tile.backgroundColor = [UIColor colorWithWhite:1 alpha:0.08];
  tile.layer.cornerRadius = 16;
  tile.layoutMarginsRelativeArrangement = YES;
  tile.layoutMargins = UIEdgeInsetsMake(10, 8, 10, 8);
  return tile;
}

UIView* Section(NSString* heading, NSString* text) {
  return Column(@[
    Line(heading, [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold], Gold()),
    Line(text, [UIFont systemFontOfSize:14], [UIColor colorWithWhite:1 alpha:0.88]),
  ], 4);
}

NSString* const kMeaning =
    @"iOS กำหนดว่าแต่ละแอปใช้แรมได้เท่าไร ถ้าใช้เกิน iOS จะปิดแอปทันที เห็นเป็นเกมเด้งออกโดยไม่มีข้อความ "
     "การปลดแรมคือเซ็นแอปด้วยสิทธิ์ Increased Memory Limit ของ Apple ให้แอปใช้แรมได้มากขึ้น "
     "ไม่ได้เพิ่มแรมของเครื่อง และไม่ต้องเจลเบรก";
NSString* const kRaised =
    @"แอปนี้มีสิทธิ์ใช้แรมเพิ่มแล้ว ไม่ต้องทำอะไรอีก ทุกครั้งที่ลง Build ใหม่ให้เซ็นด้วยใบรับรองเดิม "
     "แล้วกลับมาดูหน้านี้ว่ายังขึ้นว่าปลดแรมแล้ว";
NSString* const kNotRaised =
    @"ยังเปิดเกมได้ แต่มีโอกาสเด้งมากกว่า โดยเฉพาะตอนโหลดแมตช์และเครื่องแรม 4 GB "
     "ถ้ายังไม่ปลด ให้ปิดแอปอื่นก่อนเล่น และใช้ความละเอียด 720p";
NSString* const kHow =
    @"1. ESign กับใบรับรองที่ซื้อมา: ถามผู้ขายว่าใบรองรับ Increased Memory Limit หรือไม่ "
     "ถ้าไม่รองรับ ต้องเปลี่ยนใบ ตั้งค่าใน ESign อย่างเดียวไม่พอ\n"
     "2. บัญชี Apple Developer ของตัวเอง: เปิด Increased Memory Limit ใน App ID ของแอปนี้ "
     "สร้าง provisioning profile ใหม่ แล้วนำเข้า ESign\n"
     "3. SideStore กับ Apple ID ฟรี: ใช้แอป GetMoreRam เพิ่ม Increased Memory Limit ให้ App ID ของแอปนี้\n"
     "จากนั้นเซ็นแล้วลงทับตัวเดิม ไฟล์เกมและเซฟยังอยู่ แล้วเปิดหน้านี้เช็กอีกครั้ง";
}  // namespace

@implementation MemorySheet {
  UIScrollView* _scroll;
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

  const MemoryAllowance memory = AppMemoryAllowance();
  UILabel* title = Line(memory.raised ? @"ปลดแรมแล้ว" : @"ยังไม่ปลดแรม",
                        [UIFont systemFontOfSize:20 weight:UIFontWeightBold],
                        memory.raised ? [UIColor colorWithRed:0.30 green:0.85 blue:0.53 alpha:1]
                                      : [UIColor colorWithRed:1 green:0.70 blue:0.28 alpha:1]);
  UIButton* close = GlassCapsule(@"ปิด", false, self, @selector(close));
  UIStackView* top = [[UIStackView alloc] initWithArrangedSubviews:@[title, close]];
  top.translatesAutoresizingMaskIntoConstraints = NO;

  UIStackView* numbers = [[UIStackView alloc] initWithArrangedSubviews:@[
    Number(@"แรมของเครื่อง", PhoneMemory()),
    Number(@"แอปนี้ใช้ได้สูงสุด", Amount(memory.limit)),
    Number(@"ใช้อยู่ตอนนี้", Amount(memory.used)),
  ]];
  numbers.spacing = 8;
  numbers.distribution = UIStackViewDistributionFillEqually;

  // Side by side, for a screen that is wide and low.
  UIStackView* texts = [[UIStackView alloc] initWithArrangedSubviews:@[
    Section(@"สถานะของเครื่องนี้", memory.raised ? kRaised : kNotRaised),
    Section(@"ปลดแรมคืออะไร", kMeaning),
  ]];
  texts.spacing = 24;
  texts.distribution = UIStackViewDistributionFillEqually;
  texts.alignment = UIStackViewAlignmentTop;
  NSMutableArray<UIView*>* parts = [NSMutableArray arrayWithObjects:numbers, texts, nil];
  if (!memory.raised) {
    [parts addObject:Section(@"วิธีปลดแรม", kHow)];
  }
  UIStackView* body = Column(parts, 14);
  body.translatesAutoresizingMaskIntoConstraints = NO;
  _scroll = [UIScrollView new];
  _scroll.translatesAutoresizingMaskIntoConstraints = NO;
  _scroll.indicatorStyle = UIScrollViewIndicatorStyleWhite;
  [_scroll addSubview:body];
  [card.contentView addSubview:top];
  [card.contentView addSubview:_scroll];

  UILayoutGuide* safe = self.view.safeAreaLayoutGuide;
  UIView* content = card.contentView;
  NSLayoutConstraint* wide = [card.widthAnchor constraintEqualToConstant:740];
  // As tall as the text, until the screen ends.
  NSLayoutConstraint* tall = [_scroll.heightAnchor constraintEqualToAnchor:body.heightAnchor];
  // The width comes first: otherwise the card may turn narrow and tall to suit the text.
  wide.priority = UILayoutPriorityRequired - 1;
  tall.priority = UILayoutPriorityDefaultLow;
  [NSLayoutConstraint activateConstraints:@[
    [card.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
    [card.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
    [card.widthAnchor constraintLessThanOrEqualToAnchor:safe.widthAnchor constant:-16],
    [card.heightAnchor constraintLessThanOrEqualToAnchor:self.view.heightAnchor constant:-44],
    wide, tall,
    [top.topAnchor constraintEqualToAnchor:content.topAnchor constant:14],
    [top.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:20],
    [top.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-14],
    [top.heightAnchor constraintEqualToConstant:38],
    [close.widthAnchor constraintEqualToConstant:80],
    [_scroll.topAnchor constraintEqualToAnchor:top.bottomAnchor constant:12],
    [_scroll.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:20],
    [_scroll.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-20],
    [_scroll.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-18],
    [body.topAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.topAnchor],
    [body.bottomAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.bottomAnchor],
    [body.leadingAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.leadingAnchor],
    [body.trailingAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.trailingAnchor],
    [body.widthAnchor constraintEqualToAnchor:_scroll.frameLayoutGuide.widthAnchor],
  ]];
}

// Tells that there is more to read.
- (void)viewDidAppear:(BOOL)animated {
  [super viewDidAppear:animated];
  [_scroll flashScrollIndicators];
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
  return UIInterfaceOrientationMaskLandscape;
}

- (BOOL)prefersStatusBarHidden {
  return YES;
}

- (void)close {
  [self dismissViewControllerAnimated:YES completion:nil];
}

@end
