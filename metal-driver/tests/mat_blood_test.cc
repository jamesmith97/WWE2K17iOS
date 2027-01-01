// Checks mat_blood.h on any computer:
//   c++ -std=c++20 -I.. mat_blood_test.cc -o /tmp/t && /tmp/t
#include "mat_blood.h"

#include <cstdio>
#include <cstdlib>

using namespace mat_blood;

#define CHECK(x) \
  if (!(x)) { std::printf("%d: %s\n", __LINE__, #x); std::exit(1); }

int main() {
  constexpr uint32_t kSize = 1024;
  std::vector<uint8_t> all(kSize * kSize * 4, 160);
  for (uint32_t seed = 0; seed < 3000; ++seed) {
    // Also at the ropes and outside them.
    Random random(seed);
    const Spill spill{random(-340, 340), random(-340, 340), Kind(seed % 3), seed};
    const auto drops = Drops(spill);
    const Rect rect = Touched(drops, kSize, kSize);
    if (drops.empty()) {
      CHECK(!rect.width || !rect.height);
      continue;
    }
    CHECK(rect.width && rect.height);
    CHECK(rect.x + rect.width <= kSize && rect.y + rect.height <= kSize);
    std::vector<uint8_t> part(size_t(rect.width) * rect.height * 4, 160);
    Paint(drops, part.data(), rect, kSize, kSize);
    // What the part shows is what painting on the whole would.
    if (seed < 60) {
      std::vector<uint8_t> whole = all;
      Paint(drops, whole.data(), {0, 0, kSize, kSize}, kSize, kSize);
      size_t changed = 0, inside = 0;
      for (size_t i = 0; i < whole.size(); i += 4) changed += whole[i + 1] != 160;
      for (uint32_t y = 0; y < rect.height; ++y)
        for (uint32_t x = 0; x < rect.width; ++x) {
          const uint8_t* a = &part[(size_t(y) * rect.width + x) * 4];
          const uint8_t* b = &whole[(size_t(y + rect.y) * kSize + x + rect.x) * 4];
          CHECK(a[0] == b[0] && a[1] == b[1] && a[2] == b[2] && a[3] == 160);
          inside += a[1] != 160;
        }
      CHECK(changed == inside);
      // Red, and at the wrestler.
      CHECK(changed > 0);
    }
  }
  const auto far = Drops({1000, 1000, Kind::kBurst, 1});
  CHECK(far.empty());
  texture_files::Picture picture{4, 4, std::vector<uint8_t>(64, 77)};
  const auto twice = Double(picture);
  CHECK(twice.width == 8 && twice.rgba.size() == 256);
  for (uint8_t value : twice.rgba) CHECK(value == 77);
  std::puts("ok");
}
