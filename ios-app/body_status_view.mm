#import "body_status_view.h"

#include "../body_status.h"

#import <QuartzCore/QuartzCore.h>

#include <algorithm>
#include <cstddef>
#include <iterator>
#include <ranges>
#include <span>
#include <utility>
#include <vector>

namespace {
constexpr CGFloat kPersonWidth = 46;
constexpr CGFloat kHeight = 57;
constexpr CGFloat kFigureHeight = 43;
constexpr CGFloat kTop = 3;  // Above the figure.

// A wrestler from the front, 180 units tall. x counts from the middle of the body. The head, the body,
// the hair and the trunks are the right halves of their outlines; the arm and the leg are the right.
constexpr CGFloat kUnits = 180;
constexpr CGPoint kHead[] = {
    {0, 2}, {5.5, 3}, {8.6, 7.5}, {8.8, 13}, {9.8, 15.5}, {8.6, 20}, {6.8, 25}, {3.2, 28.6},
    {0, 29.2}};
constexpr CGPoint kBody[] = {
    {0, 25}, {6.4, 25}, {7.2, 30}, {11.5, 33.8}, {18.5, 36.6}, {24, 39.5}, {25, 46}, {23.4, 54},
    {22.4, 61}, {20, 70}, {18.4, 77}, {18.6, 83}, {19.8, 89}, {14.5, 95}, {8, 100}, {3, 103.5},
    {0, 104}};
constexpr CGPoint kArm[] = {
    {18.6, 37.2}, {25.5, 36.6}, {32, 40}, {35.4, 47}, {35.4, 54}, {37, 61}, {37.2, 67}, {41.4, 73},
    {44.4, 81}, {44.6, 89}, {43.8, 94.5}, {46.2, 98.5}, {46.6, 104}, {44.4, 109}, {40.4, 109.4},
    {38, 105}, {38.4, 99}, {37.8, 94}, {35.4, 87}, {31.6, 80}, {30, 74}, {27, 67.5}, {24.8, 60},
    {23.6, 52}, {22, 45}};
constexpr CGPoint kLeg[] = {
    {19.4, 87}, {23, 96}, {24.6, 107}, {23.6, 119}, {20.8, 130}, {20.8, 136}, {23, 145},
    {21.6, 155}, {18.6, 164}, {18.8, 169}, {22, 173.5}, {22, 177}, {14, 177.6}, {10, 176},
    {10.4, 168}, {10.4, 162}, {8.4, 152}, {7.8, 142}, {9.2, 134}, {7.6, 125}, {3.8, 113},
    {1.2, 102.5}, {8, 96.5}, {14, 91.5}};
constexpr CGPoint kHair[] = {
    {0, -2}, {8, 0}, {12, 8}, {10, 13.5}, {8, 12.5}, {6.6, 8}, {3, 7}, {0, 7.4}};
constexpr CGPoint kTrunks[] = {
    {0, 87.5}, {10, 87}, {24, 83}, {22, 96}, {10, 106}, {0, 108}};
constexpr CGPoint kBoot[] = {
    {5, 146}, {15, 148.5}, {26, 146}, {26, 180}, {4, 180}};
// The face and the muscles, each line with its mirror image.
const std::vector<CGPoint> kLines[] = {
    {{2, 14.8}, {4.2, 13.8}, {6.4, 14.6}},
    {{0, 23.6}, {2.8, 23.2}},
    {{1.2, 55}, {7, 57.8}, {14, 57}, {20.5, 51.5}},
    {{0, 42}, {0, 55}, {0, 82}},
    {{2, 65}, {8, 64.4}, {10.2, 62}},
    {{2, 72.5}, {8.6, 72}},
    {{2, 80}, {8, 79.4}},
    {{11.5, 60}, {11, 72}, {12, 84}},
    {{3, 36.8}, {10, 38.6}, {18, 39}},
    {{26, 57}, {29.6, 54.4}, {34, 53}},
    {{30.8, 75}, {35, 72.6}, {37, 68}},
    {{18.6, 99}, {17.6, 112}, {16.2, 124}},
    {{10.2, 107}, {12.4, 118}, {12.8, 126}},
    {{11, 131}, {14.6, 129.4}, {18.6, 131}},
    {{12, 138}, {15, 139.4}, {18.4, 138}},
    {{15.6, 142}, {17, 152}, {16, 161}},
};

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

using Points = std::vector<CGPoint>;

Points Mirrored(std::span<const CGPoint> points) {
  Points mirrored;
  for (const CGPoint& point : points) {
    mirrored.push_back({-point.x, point.y});
  }
  return mirrored;
}

// The whole outline of which `right` is the half.
Points BothSides(std::span<const CGPoint> right) {
  Points outline(right.begin(), right.end());
  for (const CGPoint& point : right | std::views::reverse) {
    if (point.x != 0) {
      outline.push_back({-point.x, point.y});
    }
  }
  return outline;
}

// A smooth curve through the points.
UIBezierPath* Curve(std::span<const CGPoint> points, bool closed) {
  const auto count = static_cast<ptrdiff_t>(points.size());
  const auto at = [&](ptrdiff_t i) {
    return points[closed ? (i + count) % count : std::clamp<ptrdiff_t>(i, 0, count - 1)];
  };
  UIBezierPath* path = [UIBezierPath bezierPath];
  [path moveToPoint:points[0]];
  for (ptrdiff_t i = 0; i < (closed ? count : count - 1); ++i) {
    const CGPoint before = at(i - 1), from = at(i), to = at(i + 1), after = at(i + 2);
    [path addCurveToPoint:to
            controlPoint1:CGPointMake(from.x + (to.x - before.x) / 6, from.y + (to.y - before.y) / 6)
            controlPoint2:CGPointMake(to.x - (after.x - from.x) / 6, to.y - (after.y - from.y) / 6)];
  }
  if (closed) {
    [path closePath];
  }
  return path;
}

void Stroke(UIBezierPath* path, CGFloat width, CGFloat darkness) {
  path.lineWidth = width;
  path.lineCapStyle = kCGLineCapRound;
  path.lineJoinStyle = kCGLineJoinRound;
  [[UIColor colorWithWhite:0 alpha:darkness] setStroke];
  [path stroke];
}

// `covered` is what hair or clothes cover, drawn darker. The edges are shaded, so the part looks round.
void DrawPart(const Points& outline, float health, const Points& covered) {
  CGContextRef context = UIGraphicsGetCurrentContext();
  UIBezierPath* path = Curve(outline, true);
  CGContextSaveGState(context);
  [path addClip];
  [HealthColor(health) setFill];
  [path fill];
  if (!covered.empty()) {
    [[UIColor colorWithWhite:0 alpha:0.36] setFill];
    [Curve(covered, true) fill];
  }
  Stroke(path, 11, 0.13);
  Stroke(path, 6, 0.17);
  CGContextRestoreGState(context);
  Stroke(path, 1.2, 0.9);
}

void DrawFigure(const WrestlerStatus& status) {
  DrawPart(Points(std::begin(kArm), std::end(kArm)), status.health[2], {});
  DrawPart(Mirrored(kArm), status.health[2], {});
  DrawPart(Points(std::begin(kLeg), std::end(kLeg)), status.health[3],
           Points(std::begin(kBoot), std::end(kBoot)));
  DrawPart(Mirrored(kLeg), status.health[3], Mirrored(kBoot));
  DrawPart(BothSides(kBody), status.health[1], BothSides(kTrunks));
  DrawPart(BothSides(kHead), status.health[0], BothSides(kHair));
  for (const Points& line : kLines) {
    Stroke(Curve(line, false), 1.2, 0.38);
    Stroke(Curve(Mirrored(line), false), 1.2, 0.38);
  }
}

// The outlines of a part, by its place in WrestlerStatus::health.
std::vector<Points> Outlines(size_t part) {
  switch (part) {
    case 0:
      return {BothSides(kHead)};
    case 1:
      return {BothSides(kBody)};
    case 2:
      return {Points(std::begin(kArm), std::end(kArm)), Mirrored(kArm)};
    default:
      return {Points(std::begin(kLeg), std::end(kLeg)), Mirrored(kLeg)};
  }
}
}  // namespace

@implementation BodyStatusView {
  BOOL _right;
  std::vector<WrestlerStatus> _shown;
  // The blinks of the parts hit last, named after the wrestler and the part.
  NSMutableDictionary<NSString*, CALayer*>* _blinks;
}

- (instancetype)initOnRight:(BOOL)right {
  if ((self = [super initWithFrame:CGRectZero])) {
    _right = right;
    self.backgroundColor = [UIColor colorWithWhite:0.045 alpha:0.4];
    self.layer.cornerRadius = 8;
    self.clipsToBounds = YES;
    self.userInteractionEnabled = NO;
    self.contentMode = UIViewContentModeRedraw;
    self.hidden = YES;
    _blinks = [NSMutableDictionary dictionary];
  }
  return self;
}

- (BOOL)refresh {
  std::vector<WrestlerStatus> now;
  std::vector<WrestlerStatus> everyone = BodyStatus();
  for (size_t i = _right ? 1 : 0; i < everyone.size(); i += 2) {
    now.push_back(std::move(everyone[i]));
  }
  if (now == _shown) {
    return NO;
  }
  const BOOL resized = now.size() != _shown.size();
  const std::vector<WrestlerStatus> before = std::exchange(_shown, std::move(now));
  self.hidden = _shown.empty();
  [self setNeedsDisplay];
  if (resized) {
    // The figures move.
    for (CALayer* blink in _blinks.allValues) {
      [blink removeFromSuperlayer];
    }
    [_blinks removeAllObjects];
    return YES;
  }
  for (size_t i = 0; i < _shown.size(); ++i) {
    for (size_t part = 0; part < _shown[i].health.size(); ++part) {
      if (_shown[i].name == before[i].name && _shown[i].health[part] < before[i].health[part]) {
        [self blinkPart:part ofPerson:i];
      }
    }
  }
  return NO;
}

// The middle of the wrestler's figure.
- (CGFloat)middleOfPerson:(size_t)person {
  const CGFloat step = CGRectGetWidth(self.bounds) / _shown.size();
  // From the edge of the screen inwards.
  return step * ((_right ? _shown.size() - 1 - person : person) + 0.5);
}

// Blinks a part that was hit three times in white. Another hit starts it again.
- (void)blinkPart:(size_t)part ofPerson:(size_t)person {
  NSString* key = [NSString stringWithFormat:@"%zu.%zu", person, part];
  CAShapeLayer* blink = static_cast<CAShapeLayer*>(_blinks[key]);
  if (!blink) {
    UIBezierPath* path = [UIBezierPath bezierPath];
    for (const Points& outline : Outlines(part)) {
      [path appendPath:Curve(outline, true)];
    }
    const CGFloat scale = kFigureHeight / kUnits;
    CGAffineTransform place = CGAffineTransformMakeTranslation([self middleOfPerson:person], kTop);
    [path applyTransform:CGAffineTransformScale(place, scale, scale)];
    blink = [CAShapeLayer layer];
    blink.path = path.CGPath;
    blink.fillColor = UIColor.whiteColor.CGColor;
    blink.opacity = 0;
    [self.layer addSublayer:blink];
    _blinks[key] = blink;
  }
  CAKeyframeAnimation* animation = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
  animation.calculationMode = kCAAnimationDiscrete;
  animation.values = @[ @0.95, @0, @0.95, @0, @0.95, @0 ];
  animation.duration = 0.75;
  [blink addAnimation:animation forKey:@"blink"];
}

- (CGSize)fullSize {
  return CGSizeMake(kPersonWidth * _shown.size(), kHeight);
}

- (void)drawRect:(CGRect)rect {
  if (_shown.empty()) {
    return;
  }
  const CGFloat step = CGRectGetWidth(self.bounds) / _shown.size();
  NSMutableParagraphStyle* centred = [NSMutableParagraphStyle new];
  centred.alignment = NSTextAlignmentCenter;
  centred.lineBreakMode = NSLineBreakByTruncatingTail;
  NSMutableDictionary* style = [@{
    NSForegroundColorAttributeName : [UIColor colorWithWhite:1 alpha:0.95],
    NSParagraphStyleAttributeName : centred,
  } mutableCopy];
  CGContextRef context = UIGraphicsGetCurrentContext();
  for (size_t i = 0; i < _shown.size(); ++i) {
    const CGFloat middle = [self middleOfPerson:i];
    CGContextSaveGState(context);
    CGContextTranslateCTM(context, middle, kTop);
    CGContextScaleCTM(context, kFigureHeight / kUnits, kFigureHeight / kUnits);
    DrawFigure(_shown[i]);
    CGContextRestoreGState(context);
    NSString* name = [NSString stringWithUTF8String:_shown[i].name.c_str()] ?: @"";
    // A long name is written smaller.
    CGFloat size = 7.5;
    do {
      size -= 0.5;
      style[NSFontAttributeName] = [UIFont systemFontOfSize:size weight:UIFontWeightSemibold];
    } while (size > 4.5 && [name sizeWithAttributes:style].width > step - 2);
    [name drawInRect:CGRectMake(middle - step / 2 + 1, kFigureHeight + 4, step - 2, 10)
       withAttributes:style];
  }
}
@end
