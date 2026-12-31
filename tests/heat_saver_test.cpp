// Checks ios-app/heat_saver.h.
//   c++ -std=c++20 tests/heat_saver_test.cpp -o /tmp/heat_saver_test && /tmp/heat_saver_test

#include "../ios-app/heat_saver.h"

#include <cstdio>

int main() {
  int failures = 0;
  double now = 1000.0;
  HeatSaver saver;
  const auto run = [&](double seconds, int heat, bool in_match, double fps) {
    int saving = 0;
    for (double t = 0.0; t < seconds; t += 0.5) {
      now += 0.5;
      saving = saver.Update(now, heat, in_match, fps, 60.0);
    }
    return saving;
  };
  const auto check = [&failures](int saving, int expected, const char* what) {
    if (saving != expected) {
      std::printf("%s: %d, not %d\n", what, saving, expected);
      ++failures;
    }
  };
  check(run(60, 1, true, 40), 0, "slow but cool");
  check(run(1, 2, false, 60), 1, "hot");
  check(run(300, 2, true, 59), 1, "hot and fast");
  check(run(300, 2, false, 30), 1, "hot, in a scene that runs at 30");
  check(run(5, 2, true, 45), 1, "slow for a moment");
  check(run(10, 2, true, 59), 1, "fast again");
  check(run(7, 2, true, 45), 2, "slow for long");
  check(run(60, 3, true, 45), 3, "still slow");
  check(run(30, 1, true, 60), 3, "cool for a short time");
  check(run(35, 1, true, 60), 2, "cool for a minute");
  check(run(200, 0, true, 60), 0, "cool for long");
  check(run(1, 2, true, 60), 1, "hot again");
  saver.SetRecording(true);
  check(run(20, 2, true, 30), 3, "slow while recording");
  saver.SetRecording(false);
  check(run(10, 2, true, 60), 1, "back after recording");
  if (failures == 0) {
    std::puts("heat_saver_test passed");
  }
  return failures != 0;
}
