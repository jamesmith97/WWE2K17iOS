#import "body_status_view.h"

#include "../body_status.h"

#include <algorithm>
#include <vector>

namespace {
constexpr CGFloat kPersonWidth = 58;
constexpr CGFloat kHeight = 72;
// The figure is drawn on a grid of this size.
constexpr CGFloat kFigureWidth = 30;
constexpr CGFloat kFigureHeight = 54;

// The game's own steps: above 64% of the health, down to 30%, below, and none left.
UIColor* HealthColor(float health) {
  if (health > 0.64f) {
    return [UIColor colorWithRed:0.25 green:0.70 blue:1.00 alpha:1];
  }
  if (health > 0.30f) {
    return [UIColor colorWithRed:1.00 green:0.84 blue:0.20 alpha:1];
  }
  if (health > 0.0f) {
    return [UIColor colorWithRed:1.00 green:0.52 blue:0.10 alpha:1];
  }
  return [UIColor colorWithRed:0.95 green:0.16 blue:0.14 alpha:1];
}

// A limb from `from` to `to`, as wide at each end as told, with a mirrored one on the other side.
void FillLimbs(CGPoint from, CGFloat fromWidth, CGPoint to, CGFloat toWidth) {
  for (const CGFloat side : {-1.0, 1.0}) {
    const auto x = [side](CGFloat offset) { return kFigureWidth / 2 + side * offset; };
    UIBezierPath* limb = [UIBezierPath bezierPath];
    [limb moveToPoint:CGPointMake(x(from.x - fromWidth / 2), from.y)];
    [limb addLineToPoint:CGPointMake(x(from.x + fromWidth / 2), from.y)];
    [limb addLineToPoint:CGPointMake(x(to.x + toWidth / 2), to.y)];
    [limb addLineToPoint:CGPointMake(x(to.x - toWidth / 2), to.y)];
    [limb closePath];
    limb.lineWidth = 1.5;
    limb.lineJoinStyle = kCGLineJoinRound;
    [limb fill];
    [limb stroke];
  }
}

void DrawFigure(const WrestlerStatus& status) {
  // The arms and legs first, so the body covers where they join.
  [HealthColor(status.health[2]) set];
  FillLimbs({8.5, 15.5}, 4.5, {11.5, 24}, 4);
  FillLimbs({11.5, 24}, 4, {12, 33}, 3);
  [HealthColor(status.health[3]) set];
  FillLimbs({3.8, 32}, 5, {5, 42}, 4.5);
  FillLimbs({5, 42}, 4.5, {5.5, 52}, 3);

  [HealthColor(status.health[1]) set];
  UIBezierPath* body = [UIBezierPath bezierPath];
  const CGFloat middle = kFigureWidth / 2;
  [body moveToPoint:CGPointMake(middle - 7, 14)];
  [body addLineToPoint:CGPointMake(middle + 7, 14)];
  [body addLineToPoint:CGPointMake(middle + 4.6, 24)];
  [body addLineToPoint:CGPointMake(middle + 5.4, 31)];
  [body addLineToPoint:CGPointMake(middle - 5.4, 31)];
  [body addLineToPoint:CGPointMake(middle - 4.6, 24)];
  [body closePath];
  body.lineWidth = 1.5;
  body.lineJoinStyle = kCGLineJoinRound;
  [body fill];
  [body stroke];

  [HealthColor(status.health[0]) set];
  [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(middle - 4, 2.5, 8, 10)] fill];
}
}  // namespace

@implementation BodyStatusView {
  std::vector<WrestlerStatus> _shown;
}

- (instancetype)initWithFrame:(CGRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.backgroundColor = [UIColor colorWithWhite:0.045 alpha:0.5];
    self.layer.cornerRadius = 10;
    self.clipsToBounds = YES;
    self.userInteractionEnabled = NO;
    self.contentMode = UIViewContentModeRedraw;
    self.hidden = YES;
  }
  return self;
}

- (BOOL)refresh {
  std::vector<WrestlerStatus> now = BodyStatus();
  if (now == _shown) {
    return NO;
  }
  const BOOL resized = now.size() != _shown.size();
  _shown = std::move(now);
  self.hidden = _shown.empty();
  [self setNeedsDisplay];
  return resized;
}

- (CGSize)sizeForWidth:(CGFloat)width {
  return CGSizeMake(std::clamp<CGFloat>(width, 0, kPersonWidth * _shown.size()), kHeight);
}

- (void)drawRect:(CGRect)rect {
  if (_shown.empty()) {
    return;
  }
  const CGFloat step = CGRectGetWidth(self.bounds) / _shown.size();
  NSMutableParagraphStyle* centred = [NSMutableParagraphStyle new];
  centred.alignment = NSTextAlignmentCenter;
  centred.lineBreakMode = NSLineBreakByTruncatingTail;
  NSDictionary* style = @{
    NSFontAttributeName : [UIFont systemFontOfSize:8 weight:UIFontWeightSemibold],
    NSForegroundColorAttributeName : [UIColor colorWithWhite:1 alpha:0.95],
    NSParagraphStyleAttributeName : centred,
  };
  CGContextRef context = UIGraphicsGetCurrentContext();
  for (size_t i = 0; i < _shown.size(); ++i) {
    CGContextSaveGState(context);
    CGContextTranslateCTM(context, step * (i + 0.5) - kFigureWidth / 2, 4);
    DrawFigure(_shown[i]);
    CGContextRestoreGState(context);
    NSString* name = [NSString stringWithUTF8String:_shown[i].name.c_str()] ?: @"";
    [name drawInRect:CGRectMake(step * i + 2, kFigureHeight + 5, step - 4, 11) withAttributes:style];
  }
}
@end
