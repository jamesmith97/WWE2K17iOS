#pragma once

#include <algorithm>
#include <cmath>

// Default positions of the touch controls and the run gesture. Kept free of UIKit so that
// tests/touch_layout_test.cpp can check it on any machine.
namespace touch {

struct Rect {
  double x = 0, y = 0, width = 0, height = 0;
  double right() const { return x + width; }
  double bottom() const { return y + height; }
  double midX() const { return x + width / 2; }
  double midY() const { return y + height / 2; }
};

inline Rect Centered(double x, double y, double width, double height) {
  return {x - width / 2, y - height / 2, width, height};
}

struct Layout {
  Rect move, look;
  Rect a, b, x, y;
  Rect up, down, left, right;
  Rect lb, rb, lt, rt;
  Rect l3, r3, view, menu;
};

// WWE 2K17 combines controls in ways that decide which thumb each one belongs to:
//   left stick + LB        enter or leave the ring   -> LB is on the right
//   left stick + LT (+ RT) run, drag an opponent     -> the stick runs by itself (RunGesture)
//   RB + A/B/X/Y           limb targeting            -> RB is on the left
//   LT + RT                chain grapple hold        -> one on each side
// The face buttons are used most, so they take the right corner. RT, the timed reversal, is the
// largest button and sits next to them. The D-pad only taunts, so it is out of the way.
// `statsRight` is the right edge of the performance HUD, which the D-pad keeps clear of.
inline Layout DefaultLayout(const Rect& safe, double statsRight) {
  const double edge = std::clamp(safe.width * 0.045, 20.0, 42.0);
  const double bottom = safe.bottom() - std::clamp(safe.height * 0.05, 17.0, 35.0);
  const double left = safe.x + edge;
  const double right = safe.right() - edge;
  const double scale = std::clamp(safe.height / 380.0, 0.82, 1.13);
  const double gap = 8 * scale;

  Layout l;
  const double moveSize = 112 * scale;
  l.move = {left, bottom - moveSize, moveSize, moveSize};

  const double small = std::max(44.0, 46 * scale);
  const double sideWidth = 56 * scale;
  const double sideX = l.move.right() + gap + sideWidth / 2;
  l.rb = Centered(sideX, bottom - small / 2, sideWidth, small);
  l.lt = Centered(sideX, l.rb.y - 6 - small / 2, sideWidth, small);

  const double dpad = 44;
  const double dpadStep = dpad + 1;
  const double dpadX = std::max(left + dpadStep + dpad / 2, statsRight + 4 + dpad / 2);
  const double dpadY = std::min(l.move.y, l.lt.y) - gap - dpad / 2 - dpadStep;
  l.up = Centered(dpadX, dpadY - dpadStep, dpad, dpad);
  l.down = Centered(dpadX, dpadY + dpadStep, dpad, dpad);
  l.left = Centered(dpadX - dpadStep, dpadY, dpad, dpad);
  l.right = Centered(dpadX + dpadStep, dpadY, dpad, dpad);

  const double face = std::max(46.0, 52 * scale);
  const double faceStep = face + 2;
  const double faceX = right - faceStep - face / 2;
  const double faceY = bottom - faceStep - face / 2;
  l.y = Centered(faceX, faceY - faceStep, face, face);
  l.a = Centered(faceX, faceY + faceStep, face, face);
  l.x = Centered(faceX - faceStep, faceY, face, face);
  l.b = Centered(faceX + faceStep, faceY, face, face);

  const double lookSize = 94 * scale;
  l.look = {l.x.x - gap - lookSize, bottom - lookSize, lookSize, lookSize};
  const double reverse = 60 * scale;
  l.rt = {l.look.x, l.look.y - gap - reverse, lookSize, reverse};
  l.lb = Centered(faceX, l.y.y - gap - small / 2, 72 * scale, small);

  // Rarely used buttons share the space left between the two hands.
  const double center = (l.rb.right() + l.look.x) / 2;
  l.view = Centered(center - 33, bottom - 22, 62, 44);
  l.menu = Centered(center + 33, bottom - 22, 62, 44);
  l.l3 = Centered(center - 33, bottom - 72, 62, 44);
  l.r3 = Centered(center + 33, bottom - 72, 62, 44);
  return l;
}

// Pushing the left stick well past its rim holds LT, so one thumb can move and run. It lets go
// closer in than it starts, so a thumb resting near the limit does not flicker between the two.
class RunGesture {
 public:
  // `distance` is from the stick's centre, in stick diameters. The rim is at 0.5.
  bool Update(double distance) {
    running_ = distance > (running_ ? kStop : kStart);
    return running_;
  }
  void Reset() { running_ = false; }
  static constexpr double kStart = 0.62;
  static constexpr double kStop = 0.52;

 private:
  bool running_ = false;
};

}  // namespace touch
