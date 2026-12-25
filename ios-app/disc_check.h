// Reads the folders of an Xbox 360 disc image, so the launcher can tell whether a picked file is a
// whole disc of the kind this app was made from, and unpack it. The same reading as
// tools/verify_disc.py, kept free of UIKit so it can be tested on any computer.

#pragma once

#include <algorithm>
#include <array>
#include <cstdint>
#include <cstring>
#include <istream>
#include <optional>
#include <set>
#include <string>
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

struct Entry {
  std::string name;
  Extent extent;
  bool folder = false;
};

// The entries of one folder, a binary tree of entries that name each other by position. Nothing if
// the image ends inside it.
inline std::optional<std::vector<Entry>> ReadFolder(std::istream& image, uint64_t partition,
                                                    const Extent& folder) {
  constexpr size_t kHeader = 14;
  constexpr uint8_t kFolderAttribute = 0x10;
  const uint32_t size = folder.length;
  std::vector<uint8_t> table(size);
  if (size > kMaxDirectory || !ReadAt(image, folder.offset, table.data(), size)) {
    return std::nullopt;
  }
  std::vector<Entry> entries;
  std::vector<size_t> pending{0};
  std::set<size_t> visited;
  while (!pending.empty()) {
    const size_t at = pending.back();
    pending.pop_back();
    if (at + kHeader > size || !visited.insert(at).second) {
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
    if (name != 0 && at + kHeader + name <= size) {
      entries.push_back({std::string(reinterpret_cast<const char*>(entry + kHeader), name),
                         {partition + Little32(entry + 4) * kSector, Little32(entry + 8)},
                         (entry[12] & kFolderAttribute) != 0});
    }
    for (const uint16_t child : {left, right}) {
      if (child) {
        pending.push_back(size_t(child) * 4);
      }
    }
  }
  return entries;
}

struct Root {
  uint64_t partition = 0;
  Extent folder;
};

// The image's root folder, or nothing if this is not an Xbox 360 disc image.
inline std::optional<Root> FindRoot(std::istream& image) {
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
    return Root{partition, {partition + Little32(&head[20]) * kSector, size}};
  }
  return std::nullopt;
}

// Where default.xex lies in the image, or nothing if it has none.
inline std::optional<Extent> FindExecutable(std::istream& image) {
  constexpr std::string_view wanted = "default.xex";
  const auto root = FindRoot(image);
  const auto entries = root ? ReadFolder(image, root->partition, root->folder) : std::nullopt;
  if (!entries) {
    return std::nullopt;
  }
  for (const Entry& entry : *entries) {
    if (!entry.folder && std::ranges::equal(entry.name, wanted, [](char a, char b) {
          return (a >= 'A' && a <= 'Z' ? a + 32 : a) == b;
        })) {
      return entry.extent;
    }
  }
  return std::nullopt;
}

struct File {
  std::string path;  // with '/', from the disc's root
  Extent extent;
};

struct Contents {
  std::vector<File> files;
  uint64_t bytes = 0;   // of all the files
  // The size the image must have to hold everything that was found. Larger than the image when it
  // is cut off; folders past its end are not listed then.
  uint64_t needed = 0;
};

// Every file on the disc, or nothing if this is not an Xbox 360 disc image.
inline std::optional<Contents> List(std::istream& image) {
  const auto root = FindRoot(image);
  if (!root) {
    return std::nullopt;
  }
  Contents contents;
  std::vector<File> folders{{"", root->folder}};
  std::set<uint64_t> visited;
  while (!folders.empty()) {
    const File folder = std::move(folders.back());
    folders.pop_back();
    if (!visited.insert(folder.extent.offset).second) {
      continue;
    }
    contents.needed = std::max(contents.needed, folder.extent.offset + folder.extent.length);
    const auto entries = ReadFolder(image, root->partition, folder.extent);
    if (!entries) {
      continue;
    }
    for (const Entry& entry : *entries) {
      // The names become paths on the phone.
      if (entry.name.find_first_of(std::string_view("/\\\0", 3)) != std::string::npos ||
          entry.name == "." || entry.name == "..") {
        return std::nullopt;
      }
      File found{folder.path + entry.name, entry.extent};
      if (entry.folder) {
        found.path += '/';
        if (entry.extent.length) {
          folders.push_back(std::move(found));
        }
        continue;
      }
      if (entry.extent.length) {
        contents.needed = std::max(contents.needed, entry.extent.offset + entry.extent.length);
      }
      contents.bytes += entry.extent.length;
      contents.files.push_back(std::move(found));
    }
  }
  return contents;
}

}  // namespace disc
