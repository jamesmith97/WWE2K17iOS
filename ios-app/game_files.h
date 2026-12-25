// The game's files, unpacked from the disc image into a folder: unpacking, and checking them later
// against the list written then. Free of UIKit, like disc_check.h, for tests/game_files_test.cpp.

#pragma once

#include <algorithm>
#include <cstdint>
#include <filesystem>
#include <fstream>
#include <functional>
#include <optional>
#include <sstream>
#include <string>
#include <system_error>
#include <vector>

#include <zlib.h>

#include "disc_check.h"

namespace game_files {

namespace fs = std::filesystem;

struct Record {
  uint32_t checksum = 0;
  uint64_t size = 0;
  std::string path;
};

// Told the bytes done and the total. Returns false to stop.
using Progress = std::function<bool(uint64_t, uint64_t)>;

enum class Unpacking { kDone, kStopped, kReadFailed, kWriteFailed };

inline bool WriteList(const fs::path& list, const std::vector<Record>& records) {
  std::ofstream out(list, std::ios::binary | std::ios::trunc);
  for (const Record& record : records) {
    out << record.checksum << ' ' << record.size << ' ' << record.path << '\n';
  }
  out.close();
  return !out.fail();
}

inline std::vector<Record> ReadList(const fs::path& list) {
  std::vector<Record> records;
  std::ifstream in(list, std::ios::binary);
  for (std::string line; std::getline(in, line);) {
    std::istringstream words(line);
    Record record;
    if (words >> record.checksum >> record.size && words.get() == ' ' &&
        std::getline(words, record.path) && !record.path.empty()) {
      records.push_back(std::move(record));
    }
  }
  return records;
}

// Unpacks into `folder`, which takes its name only once complete, and writes `list`.
inline Unpacking Unpack(std::istream& image, const disc::Contents& contents, const fs::path& folder,
                        const fs::path& list, const Progress& progress) {
  std::error_code ec;
  fs::path partial = folder;
  partial += ".partial";
  fs::remove_all(partial, ec);
  std::vector<Record> records;
  std::vector<char> buffer(4 << 20);
  uint64_t done = 0;
  const auto unpack = [&]() -> Unpacking {
    if (!fs::create_directories(partial, ec)) {
      return Unpacking::kWriteFailed;
    }
    for (const disc::File& file : contents.files) {
      const fs::path target = partial / file.path;
      fs::create_directories(target.parent_path(), ec);
      std::ofstream out(target, std::ios::binary | std::ios::trunc);
      Record record{0, file.extent.length, file.path};
      for (uint64_t at = 0; at < record.size;) {
        const size_t size = std::min<uint64_t>(buffer.size(), record.size - at);
        if (!disc::ReadAt(image, file.extent.offset + at, buffer.data(), size)) {
          return Unpacking::kReadFailed;
        }
        record.checksum = static_cast<uint32_t>(crc32(
            record.checksum, reinterpret_cast<const Bytef*>(buffer.data()), static_cast<uInt>(size)));
        if (!out.write(buffer.data(), static_cast<std::streamsize>(size))) {
          return Unpacking::kWriteFailed;
        }
        at += size;
        done += size;
        if (!progress(done, contents.bytes)) {
          return Unpacking::kStopped;
        }
      }
      out.close();
      if (out.fail()) {
        return Unpacking::kWriteFailed;
      }
      records.push_back(std::move(record));
    }
    fs::remove_all(folder, ec);
    fs::rename(partial, folder, ec);
    return !ec && WriteList(list, records) ? Unpacking::kDone : Unpacking::kWriteFailed;
  };
  const Unpacking result = unpack();
  if (result != Unpacking::kDone) {
    fs::remove_all(partial, ec);
  }
  return result;
}

struct Check {
  std::vector<std::string> missing;
  std::vector<std::string> changed;  // by a mod, or damaged
  bool finished = true;
};

// Compares sizes only, which takes no time, or with `progress` also every byte.
inline Check Compare(const fs::path& folder, const std::vector<Record>& records,
                     const Progress& progress = {}) {
  Check check;
  uint64_t total = 0;
  uint64_t done = 0;
  for (const Record& record : records) {
    total += record.size;
  }
  std::vector<char> buffer(progress ? 4 << 20 : 0);
  for (const Record& record : records) {
    std::error_code ec;
    const fs::path path = folder / record.path;
    const uint64_t size = fs::file_size(path, ec);
    if (ec) {
      check.missing.push_back(record.path);
      done += record.size;
      continue;
    }
    if (size != record.size) {
      check.changed.push_back(record.path);
      done += record.size;
      continue;
    }
    if (!progress) {
      continue;
    }
    std::ifstream in(path, std::ios::binary);
    uint32_t checksum = 0;
    uint64_t at = 0;
    while (at < size) {
      const size_t part = std::min<uint64_t>(buffer.size(), size - at);
      if (!in.read(buffer.data(), static_cast<std::streamsize>(part))) {
        break;
      }
      checksum = static_cast<uint32_t>(
          crc32(checksum, reinterpret_cast<const Bytef*>(buffer.data()), static_cast<uInt>(part)));
      at += part;
      if (!progress(done + at, total)) {
        check.finished = false;
        return check;
      }
    }
    done += size;
    if (at != size || checksum != record.checksum) {
      check.changed.push_back(record.path);
    }
  }
  return check;
}

}  // namespace game_files
