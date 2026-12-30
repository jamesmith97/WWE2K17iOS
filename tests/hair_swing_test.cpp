// Checks hair_swing.h.
//   c++ -std=c++20 tests/hair_swing_test.cpp -o /tmp/hair_swing_test && /tmp/hair_swing_test

#include "../hair_swing.h"

#include <cmath>
#include <cstdio>

int main() {
  int failures = 0;
  const auto check = [&failures](bool ok, const char* what) {
    if (!ok) {
      std::printf("%s\n", what);
      ++failures;
    }
  };
  const auto near = [](float a, float b) { return std::abs(a - b) < 1e-4f; };
  const auto same = [near](hair::Swing a, hair::Swing b) {
    return near(a.drag, b.drag) && near(a.gravity, b.gravity) && near(a.pull, b.pull);
  };
  check(same(hair::Soften({0.02f, 0.5f, 0.2f}, 1.0f), {0.02f, 0.5f, 0.2f}), "as the game has it");
  check(same(hair::Soften({0.2f, 1.0f, 0.2f}, 0.45f), {0.2f, 0.45f, 0.09f}), "a stiff strand");
  check(same(hair::Soften({0.2f, 0.2f, 0.05f}, 0.45f), {0.2f, 0.15f, 0.0375f}), "a soft strand");
  check(same(hair::Soften({0.2f, 0.1f, 0.05f}, 0.45f), {0.2f, 0.1f, 0.05f}), "a floating strand");
  check(same(hair::Soften({0.2f, 1.0f, 0.01f}, 0.45f), {0.2f, 1.0f, 0.01f}), "hardly any pull");
  check(same(hair::Soften({0.0f, 1.0f, 0.0f}, 0.45f), {0.1f, 0.45f, 0.0f}), "no drag, no pull");
  check(same(hair::Soften({1.8f, 0.0f, 0.2f}, 0.45f), {1.8f, 0.0f, 0.09f}), "no gravity");
  std::printf(failures ? "%d failed\n" : "hair swing: ok\n", failures);
  return failures != 0;
}
