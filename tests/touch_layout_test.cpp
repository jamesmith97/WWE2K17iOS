// Checks the default touch layout on a range of screens, without a phone or Xcode:
//   c++ -std=c++20 tests/touch_layout_test.cpp -o /tmp/touch_layout_test && /tmp/touch_layout_test
#include "../ios-app/touch_layout.h"

#include <cstdio>
#include <iterator>

using touch::Rect;

namespace {
int failures = 0;

void Check(bool ok, const char* screen, const char* what, const char* detail = "") {
  if (!ok) {
    std::printf("FAIL %s: %s %s\n", screen, what, detail);
    ++failures;
  }
}

bool Overlap(const Rect& a, const Rect& b) {
  constexpr double kSlack = 0.01;
  return a.x + kSlack < b.right() && b.x + kSlack < a.right() &&
         a.y + kSlack < b.bottom() && b.y + kSlack < a.bottom();
}
}  // namespace

int main() {
  // Landscape size, then the side and bottom safe area insets.
  const struct { const char* name; double width, height, side, bottom; } screens[] = {
      {"667x375 no insets", 667, 375, 0, 0},  {"812x375", 812, 375, 50, 21},
      {"844x390", 844, 390, 47, 21},          {"852x393", 852, 393, 59, 21},
      {"874x402", 874, 402, 62, 21},          {"932x430", 932, 430, 59, 21},
      {"956x440", 956, 440, 62, 21},          {"890x626", 890, 626, 0, 21},            {"1024x768", 1024, 768, 0, 20},
      {"1376x1032", 1376, 1032, 0, 20},
  };
  for (const auto& s : screens) {
    const Rect safe{s.side, 0, s.width - 2 * s.side, s.height - s.bottom};
    const Rect stats{safe.x + 8, 8, 168, 72};  // PerformanceHUD.size
    const auto l = touch::DefaultLayout(safe);
    const struct { const char* name; Rect rect; } controls[] = {
        {"move", l.move}, {"look", l.look}, {"A", l.a},       {"B", l.b},       {"X", l.x},
        {"Y", l.y},       {"up", l.up},     {"down", l.down}, {"left", l.left}, {"right", l.right},
        {"LB", l.lb},     {"RB", l.rb},     {"LT", l.lt},     {"RT", l.rt},     {"L3", l.l3},
        {"R3", l.r3},     {"View", l.view}, {"Menu", l.menu},
    };
    for (size_t i = 0; i < std::size(controls); ++i) {
      const Rect& r = controls[i].rect;
      Check(r.x >= safe.x && r.right() <= safe.right() && r.bottom() <= safe.bottom(), s.name,
            "outside the safe area:", controls[i].name);
      Check(r.y >= 56, s.name, "under the toolbar:", controls[i].name);
      Check(r.width >= 44 && r.height >= 44, s.name, "too small to hit:", controls[i].name);
      Check(!Overlap(r, stats), s.name, "covers the HUD:", controls[i].name);
      for (size_t j = i + 1; j < std::size(controls); ++j) {
        if (Overlap(r, controls[j].rect)) {
          Check(false, s.name, controls[i].name, controls[j].name);
        }
      }
    }
    // The thumb must be able to reach the running distance in every direction.
    const double run = touch::RunGesture::kStart * l.move.width;
    Check(l.move.midX() > run && s.height - l.move.midY() > run, s.name, "no room to run");
  }

  touch::RunGesture gesture;
  Check(!gesture.Update(0.5), "run", "started at the rim");
  Check(gesture.Update(0.65), "run", "did not start past the rim");
  Check(gesture.Update(0.55), "run", "stopped inside the margin");
  Check(!gesture.Update(0.5), "run", "did not stop at the rim");
  Check(!gesture.Update(0.55), "run", "restarted inside the margin");
  gesture.Update(0.7);
  gesture.Reset();
  Check(!gesture.Update(0.55), "run", "survived a reset");

  std::printf(failures ? "%d checks failed\n" : "All checks passed\n", failures);
  return failures != 0;
}
