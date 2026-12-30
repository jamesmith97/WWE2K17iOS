#import "performance_hud.h"
#import "game_settings.h"

#include <algorithm>
#include <mach/mach.h>
#include <os/proc.h>

namespace {
constexpr double kGiB = 1024.0 * 1024.0 * 1024.0;

NSString* Gigabytes(double bytes) {
  return bytes <= 0 ? @"—" : [NSString stringWithFormat:@"%.2f GB", bytes / kGiB];
}

double AppMemoryBytes() {
  task_vm_info_data_t info{};
  mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
  if (task_info(mach_task_self(), TASK_VM_INFO, reinterpret_cast<task_info_t>(&info), &count) !=
          KERN_SUCCESS || count < TASK_VM_INFO_REV1_COUNT) {
    return -1.0;
  }
  return static_cast<double>(info.phys_footprint);
}

NSString* ThermalLabel(NSProcessInfoThermalState state) {
  switch (state) {
    case NSProcessInfoThermalStateNominal:
      return @"ปกติ";
    case NSProcessInfoThermalStateFair:
      return @"อุ่น";
    case NSProcessInfoThermalStateSerious:
      return @"ร้อน";
    case NSProcessInfoThermalStateCritical:
      return @"ร้อนจัด";
  }
  return @"—";
}

UIColor* ThermalColor(NSProcessInfoThermalState state) {
  switch (state) {
    case NSProcessInfoThermalStateNominal:
      return UIColor.systemGreenColor;
    case NSProcessInfoThermalStateFair:
      return UIColor.systemYellowColor;
    case NSProcessInfoThermalStateSerious:
      return UIColor.systemOrangeColor;
    case NSProcessInfoThermalStateCritical:
      return UIColor.systemRedColor;
  }
  return UIColor.whiteColor;
}
}  // namespace

@implementation PerformanceHUD {
  UILabel* _frames;
  UILabel* _memory;
  UIView* _batteryCase;
  UIView* _batteryTip;
  UIView* _batteryFill;
  UIImageView* _batteryBolt;  // While the phone charges.
  UILabel* _battery;
  UILabel* _clock;
  UIView* _thermalDot;
  UILabel* _thermal;
  NSDateFormatter* _clockFormat;
  double _batteryLevel;
}

+ (CGSize)size {
  return CGSizeMake(168, 72);
}

- (instancetype)initWithFrame:(CGRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.backgroundColor = [UIColor colorWithWhite:0.045 alpha:0.62];
    self.layer.cornerRadius = 10;
    self.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.12].CGColor;
    self.layer.borderWidth = 1;
    self.clipsToBounds = YES;
    self.userInteractionEnabled = NO;

    _frames = [self addLabel];
    _frames.textAlignment = NSTextAlignmentCenter;
    _memory = [self addLabel];
    _battery = [self addLabel];
    _clock = [self addLabel];
    _thermal = [self addLabel];

    _batteryCase = [self addShape];
    _batteryCase.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.9].CGColor;
    _batteryCase.layer.borderWidth = 1;
    _batteryCase.layer.cornerRadius = 2;
    _batteryTip = [self addShape];
    _batteryTip.backgroundColor = [UIColor colorWithWhite:1 alpha:0.9];
    _batteryTip.layer.cornerRadius = 0.75;
    _batteryFill = [self addShape];
    _batteryFill.layer.cornerRadius = 1;
    _batteryBolt =
        [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"bolt.fill"]];
    _batteryBolt.tintColor = UIColor.whiteColor;
    _batteryBolt.contentMode = UIViewContentModeScaleAspectFit;
    // A dark edge, so it shows on the green.
    _batteryBolt.layer.shadowColor = UIColor.blackColor.CGColor;
    _batteryBolt.layer.shadowOpacity = 1;
    _batteryBolt.layer.shadowRadius = 0.8;
    _batteryBolt.layer.shadowOffset = CGSizeZero;
    _batteryBolt.hidden = YES;
    [self addSubview:_batteryBolt];
    _thermalDot = [self addShape];
    _thermalDot.layer.cornerRadius = 4;

    // A fixed locale keeps the 24-hour form and the Gregorian digits whatever the phone is set to.
    _clockFormat = [NSDateFormatter new];
    _clockFormat.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    _clockFormat.dateFormat = @"HH:mm";
    UIDevice.currentDevice.batteryMonitoringEnabled = YES;
  }
  return self;
}

- (UILabel*)addLabel {
  UILabel* label = [UILabel new];
  label.font = [UIFont monospacedDigitSystemFontOfSize:10 weight:UIFontWeightSemibold];
  label.textColor = [UIColor colorWithWhite:0.98 alpha:0.96];
  label.adjustsFontSizeToFitWidth = YES;
  label.minimumScaleFactor = 0.7;
  [self addSubview:label];
  return label;
}

- (UIView*)addShape {
  UIView* shape = [UIView new];
  [self addSubview:shape];
  return shape;
}

- (void)layoutSubviews {
  [super layoutSubviews];
  const CGFloat width = CGRectGetWidth(self.bounds);
  _frames.frame = CGRectMake(8, 3, width - 16, 21);
  _memory.frame = CGRectMake(9, 24, width - 18, 15);
  _batteryCase.frame = CGRectMake(9, 41.5, 19, 10);
  _batteryTip.frame = CGRectMake(28.5, 45, 1.5, 3);
  _batteryFill.frame = CGRectMake(10.5, 43, 16 * std::clamp(_batteryLevel, 0.0, 1.0), 7);
  _batteryBolt.frame = CGRectMake(12.5, 40, 12, 13);
  _battery.frame = CGRectMake(34, 39, 52, 15);
  _clock.frame = CGRectMake(88, 39, width - 96, 15);
  _thermalDot.frame = CGRectMake(9, 58, 8, 8);
  _thermal.frame = CGRectMake(24, 54, width - 32, 16);
}

- (void)updateWithFPS:(double)fps {
  NSString* frames = [NSString stringWithFormat:@"%.0f FPS", fps];
  NSString* time = fps > 0 ? [NSString stringWithFormat:@"  %.1f ms", 1000 / fps] : @"";
  NSMutableAttributedString* line = [[NSMutableAttributedString alloc]
      initWithString:frames
          attributes:@{
            NSFontAttributeName : [UIFont monospacedDigitSystemFontOfSize:15 weight:UIFontWeightBold],
            NSForegroundColorAttributeName : UIColor.whiteColor,
          }];
  [line appendAttributedString:[[NSAttributedString alloc]
      initWithString:time
          attributes:@{
            NSFontAttributeName : [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightRegular],
            NSForegroundColorAttributeName : [UIColor colorWithWhite:1 alpha:0.6],
          }]];
  _frames.attributedText = line;

  // The free figure is what iOS still lets this app use, not the phone's total free memory.
  _memory.text = [NSString stringWithFormat:@"แรมแอป %@  ว่าง %@", Gigabytes(AppMemoryBytes()),
                                            Gigabytes(static_cast<double>(os_proc_available_memory()))];

  const float level = UIDevice.currentDevice.batteryLevel;  // Negative when unknown.
  _batteryLevel = level;
  _batteryFill.backgroundColor = level <= 0.2f ? UIColor.systemRedColor : UIColor.systemGreenColor;
  const UIDeviceBatteryState power = UIDevice.currentDevice.batteryState;
  _batteryBolt.hidden =
      power != UIDeviceBatteryStateCharging && power != UIDeviceBatteryStateFull;
  _battery.text = level < 0 ? @"แบต —" : [NSString stringWithFormat:@"แบต %.0f%%", level * 100];
  _clock.text = [@"เวลา " stringByAppendingString:[_clockFormat stringFromDate:[NSDate date]]];

  const NSProcessInfoThermalState state = NSProcessInfo.processInfo.thermalState;
  _thermalDot.backgroundColor = ThermalColor(state);
  _thermal.textColor = ThermalColor(state);
  _thermal.text = [NSString stringWithFormat:@"อุณหภูมิ: %@%@", ThermalLabel(state),
                                             SavingPower() ? @" (ลดภาพ)" : @""];
  [self setNeedsLayout];
}
@end
