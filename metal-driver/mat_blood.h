// Blood on the ring's mat, which the game itself does not draw. No Metal or XeniOS here, so
// tests/mat_blood_test.cc can check it.
//
// The whole mat shows one texture, laid flat on it, so a place in the ring is a place in the
// picture. The ring's ropes are at about 3 m from its middle, and the game's unit is a centimeter.

#pragma once

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <vector>

#include "texture_files.h"

namespace mat_blood {

// The mats of all arenas with a ring, by the hash of the texture's largest level.
constexpr std::array<uint64_t, 6> kMats = {0x996e2dcd2502bb3e, 0x37dce3ecdebbf798,
                                           0x936c7b1b118d6c8d, 0x7875227c8a305b1c,
                                           0x8e68423a6ad1bfae, 0xf4882161506ff4a7};

inline bool IsMat(uint64_t hash) {
  return std::find(kMats.begin(), kMats.end(), hash) != kMats.end();
}

// The mat's width in centimeters, from the vertices of its mesh.
constexpr float kMatSize = 634.386f;
constexpr float kRingEdge = 312.0f;

enum class Kind : uint32_t {
  kDrip,   // From a bleeding wrestler, now and then.
  kHit,    // A hit on one who bleeds already.
  kBurst,  // The hit that starts it, or makes it worse.
};

struct Spill {
  float x = 0, z = 0;  // The wrestler's place, in centimeters from the ring's middle.
  Kind kind = Kind::kDrip;
  uint32_t seed = 0;
};

struct Drop {
  float x, z;           // Centimeters, as above.
  float length, width;  // Half of each.
  float angle;          // Of the length, from x towards z.
  float strength;       // 0 to 1.
  float wobble;         // Makes each outline its own.
};

struct Rect {
  uint32_t x = 0, y = 0, width = 0, height = 0;
};

class Random {
 public:
  explicit Random(uint32_t seed) : state_(seed * 2654435761u + 0x9E3779B9u) {}
  float operator()(float from, float to) {
    state_ ^= state_ << 13;
    state_ ^= state_ >> 17;
    state_ ^= state_ << 5;
    return from + (to - from) * (static_cast<float>(state_ >> 8) / 16777216.0f);
  }

 private:
  uint32_t state_;
};

inline std::vector<Drop> Drops(const Spill& spill) {
  constexpr float kPi = 3.14159265f;
  Random random(spill.seed);
  std::vector<Drop> drops;
  const auto add = [&](float x, float z, float length, float width, float angle) {
    if (std::abs(x) < kRingEdge && std::abs(z) < kRingEdge) {
      drops.push_back({x, z, length, width, angle, random(0.72f, 0.95f), random(0.0f, 6.28f)});
    }
  };
  if (spill.kind == Kind::kDrip) {
    const float x = spill.x + random(-18.0f, 18.0f), z = spill.z + random(-18.0f, 18.0f);
    const int count = 1 + static_cast<int>(random(0.0f, 3.0f));
    for (int i = 0; i < count; ++i) {
      const float radius = random(0.4f, 1.2f);
      add(x + random(-7.0f, 7.0f), z + random(-7.0f, 7.0f), radius * random(1.0f, 1.25f), radius,
          random(0.0f, kPi));
    }
    return drops;
  }
  const bool burst = spill.kind == Kind::kBurst;
  // Most of it flies one way.
  const float way = random(-kPi, kPi);
  const float x = spill.x + random(-14.0f, 14.0f), z = spill.z + random(-14.0f, 14.0f);
  const int count = static_cast<int>(burst ? random(34.0f, 48.0f) : random(12.0f, 20.0f));
  const float reach = burst ? 78.0f : 52.0f;
  for (int i = 0; i < count; ++i) {
    const float angle = way + (i % 4 == 0 ? random(-kPi, kPi) : random(-0.55f, 0.55f));
    const float far = random(0.0f, 1.0f);
    const float distance = reach * far * std::sqrt(far) + random(0.0f, 5.0f);
    // The big drops land near, the fine ones fly on and land at a slant.
    const float size = random(0.0f, 1.0f);
    const float radius = (0.22f + 1.5f * size * size * size) * (1.25f - 0.6f * far);
    add(x + std::cos(angle) * distance, z + std::sin(angle) * distance,
        radius * (1.0f + random(0.1f, 1.7f) * far), radius, angle);
  }
  // Where it fell thickest.
  const int pools = burst ? 4 : 1;
  for (int i = 0; i < pools; ++i) {
    const float radius = burst ? random(1.6f, 3.4f) : random(1.2f, 2.0f);
    const float angle = random(-kPi, kPi), distance = random(0.0f, burst ? 9.0f : 4.0f);
    add(x + std::cos(angle) * distance, z + std::sin(angle) * distance,
        radius * random(1.0f, 1.6f), radius, way);
  }
  return drops;
}

// The part of a picture of this size that the drops touch. Empty if none do.
inline Rect Touched(const std::vector<Drop>& drops, uint32_t width, uint32_t height) {
  float left = 1e9f, top = 1e9f, right = -1e9f, bottom = -1e9f;
  for (const Drop& drop : drops) {
    const float u = (0.5f - drop.z / kMatSize) * width, v = (0.5f + drop.x / kMatSize) * height;
    const float margin = drop.length * 1.5f * std::max(width, height) / kMatSize + 2.0f;
    left = std::min(left, u - margin), right = std::max(right, u + margin);
    top = std::min(top, v - margin), bottom = std::max(bottom, v + margin);
  }
  const auto within = [](float value, uint32_t most) {
    return static_cast<uint32_t>(std::clamp(value, 0.0f, static_cast<float>(most)));
  };
  Rect rect{within(left, width), within(top, height), 0, 0};
  rect.width = within(right + 1.0f, width) - std::min(rect.x, within(right + 1.0f, width));
  rect.height = within(bottom + 1.0f, height) - std::min(rect.y, within(bottom + 1.0f, height));
  return rect;
}

// Paints on the RGBA texels of `rect`, a part of a picture of width x height.
inline void Paint(const std::vector<Drop>& drops, uint8_t* rgba, const Rect& rect, uint32_t width,
                  uint32_t height) {
  const float per_u = width / kMatSize, per_v = height / kMatSize;
  for (const Drop& drop : drops) {
    const float u = (0.5f - drop.z / kMatSize) * width, v = (0.5f + drop.x / kMatSize) * height;
    const float margin_u = drop.length * 1.4f * per_u + 1.5f;
    const float margin_v = drop.length * 1.4f * per_v + 1.5f;
    const int x0 = std::max(static_cast<int>(u - margin_u), static_cast<int>(rect.x));
    const int x1 = std::min(static_cast<int>(u + margin_u) + 1, static_cast<int>(rect.x + rect.width));
    const int y0 = std::max(static_cast<int>(v - margin_v), static_cast<int>(rect.y));
    const int y1 = std::min(static_cast<int>(v + margin_v) + 1, static_cast<int>(rect.y + rect.height));
    const float along_x = std::cos(drop.angle), along_z = std::sin(drop.angle);
    for (int y = y0; y < y1; ++y) {
      for (int x = x0; x < x1; ++x) {
        // From the drop's middle, in centimeters.
        const float dz = -(x + 0.5f - u) / per_u, dx = (y + 0.5f - v) / per_v;
        const float a = (dx * along_x + dz * along_z) / drop.length;
        const float b = (dz * along_x - dx * along_z) / drop.width;
        const float distance = std::sqrt(a * a + b * b);
        const float around = std::atan2(b, a);
        const float edge = 1.0f + 0.07f * std::sin(3.0f * around + drop.wobble) +
                           0.03f * std::sin(5.0f * around + 2.3f * drop.wobble);
        // One texel of softness at the edge.
        const float cover = std::clamp((edge - distance) * drop.width * per_u + 0.5f, 0.0f, 1.0f);
        if (cover <= 0.0f) {
          continue;
        }
        const float alpha = cover * drop.strength;
        // Dried darker at the rim. The weave of the mat shows through.
        const float rim = 1.0f - 0.25f * std::clamp((distance / edge - 0.6f) / 0.4f, 0.0f, 1.0f);
        uint8_t* texel = rgba + (size_t(y - rect.y) * rect.width + (x - rect.x)) * 4;
        const float light = 0.6f + 0.4f * texel[1] / 160.0f;
        const float blood[3] = {118.0f * rim * light, 9.0f * rim * light, 11.0f * rim * light};
        for (int c = 0; c < 3; ++c) {
          texel[c] = static_cast<uint8_t>(
              std::clamp(texel[c] + (blood[c] - texel[c]) * alpha + 0.5f, 0.0f, 255.0f));
        }
      }
    }
  }
}

// The same picture at twice the size.
inline texture_files::Picture Double(const texture_files::Picture& from) {
  texture_files::Picture to;
  to.width = from.width * 2;
  to.height = from.height * 2;
  to.rgba.resize(size_t(to.width) * to.height * 4);
  for (uint32_t y = 0; y < to.height; ++y) {
    const uint32_t y0 = y ? (y - 1) / 2 : 0, y1 = std::min(y0 + 1, from.height - 1);
    const uint32_t down = y ? ((y & 1) ? 1 : 3) : 0;  // Quarters.
    for (uint32_t x = 0; x < to.width; ++x) {
      const uint32_t x0 = x ? (x - 1) / 2 : 0, x1 = std::min(x0 + 1, from.width - 1);
      const uint32_t right = x ? ((x & 1) ? 1 : 3) : 0;
      const auto at = [&](uint32_t column, uint32_t row) {
        return from.rgba.data() + (size_t(row) * from.width + column) * 4;
      };
      const uint8_t *a = at(x0, y0), *b = at(x1, y0), *c = at(x0, y1), *d = at(x1, y1);
      uint8_t* out = to.rgba.data() + (size_t(y) * to.width + x) * 4;
      for (int i = 0; i < 4; ++i) {
        out[i] = static_cast<uint8_t>(((a[i] * (4 - right) + b[i] * right) * (4 - down) +
                                       (c[i] * (4 - right) + d[i] * right) * down + 8) / 16);
      }
    }
  }
  return to;
}

}  // namespace mat_blood
