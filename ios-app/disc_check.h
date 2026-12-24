// Finds the game's program file in an Xbox 360 disc image, so the launcher can tell whether a
// picked file is a disc this app was made from. The same reading as tools/verify_disc.py, kept
// free of UIKit so it can be tested on any computer.

#pragma once

#include <algorithm>
#include <array>
#include <cstdint>
#include <cstring>
#include <istream>
#include <optional>
#include <set>
#include <string_view>
#include <vector>

namespace disc {

inline constexpr uint64_t kSector = 2048;
inline constexpr std::string_view kMagic = "MICROSOFT*XBOX*MEDIA";
inline constexpr std::array<uint64_t, 5> kPartitions = {0, 0xFB20, 0x20600, 0x2080000, 0xFD90000};
inline constexpr uint32_t kMaxDirectory = 32u << 20;

// SHA-256 of default.xex on the supported disc, as in disc-manifest.json. The app holds this
// program translated, so another revision cannot run.
inline constexpr std::string_view kSupportedExecutable =
    "5bf7c6b184bb909a421d3cfa0febe231648b0d75477b7359bf81a53a2e63d3df";

struct Extent {
  uint64_t offset = 0;
  uint32_t length = 0;
};

inline bool ReadAt(std::istream& image, uint64_t offset, void* to, size_t size) {
  image.clear();
  image.seekg(static_cast<std::streamoff>(offset));
  image.read(static_cast<char*>(to), static_cast<std::streamsize>(size));
  return image && static_cast<size_t>(image.gcount()) == size;
}

inline uint16_t Little16(const uint8_t* from) {
  return static_cast<uint16_t>(from[0] | from[1] << 8);
}

inline uint32_t Little32(const uint8_t* from) {
  return Little16(from) | static_cast<uint32_t>(Little16(from + 2)) << 16;
}

// Where default.xex lies in the image, or nothing if this is not an Xbox 360 disc image.
inline std::optional<Extent> FindExecutable(std::istream& image) {
  constexpr std::string_view wanted = "default.xex";
  constexpr size_t kEntry = 14;
  for (const uint64_t partition : kPartitions) {
    std::array<uint8_t, 28> head;
    if (!ReadAt(image, partition + 32 * kSector, head.data(), head.size()) ||
        std::memcmp(head.data(), kMagic.data(), kMagic.size()) != 0) {
      continue;
    }
    const uint32_t size = Little32(&head[24]);
    if (size == 0 || size > kMaxDirectory) {
      return std::nullopt;
    }
    std::vector<uint8_t> table(size);
    if (!ReadAt(image, partition + Little32(&head[20]) * kSector, table.data(), size)) {
      return std::nullopt;
    }
    // The root folder is a binary tree of entries that name each other by position.
    std::vector<size_t> pending{0};
    std::set<size_t> visited;
    while (!pending.empty()) {
      const size_t at = pending.back();
      pending.pop_back();
      if (at + kEntry > size || !visited.insert(at).second) {
        continue;
      }
      const uint8_t* entry = &table[at];
      const uint16_t left = Little16(entry);
      const uint16_t right = Little16(entry + 2);
      if (left == 0xFFFF) {
        if (at % kSector) {
          pending.push_back((at / kSector + 1) * kSector);
        }
        continue;
      }
      const size_t name = entry[13];
      if (name == wanted.size() && at + kEntry + name <= size &&
          std::equal(wanted.begin(), wanted.end(), entry + kEntry, [](char a, uint8_t b) {
            return a == (b >= 'A' && b <= 'Z' ? b + 32 : b);
          })) {
        return Extent{partition + Little32(entry + 4) * kSector, Little32(entry + 8)};
      }
      for (const uint16_t child : {left, right}) {
        if (child) {
          pending.push_back(size_t(child) * 4);
        }
      }
    }
    return std::nullopt;
  }
  return std::nullopt;
}

}  // namespace disc
