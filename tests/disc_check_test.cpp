// Checks ios-app/disc_check.h against small made-up disc images.
//   c++ -std=c++20 tests/disc_check_test.cpp -o /tmp/disc_check_test && /tmp/disc_check_test

#include "../ios-app/disc_check.h"

#include <cstdio>
#include <sstream>
#include <string>

namespace {

int failures = 0;

void Check(bool ok, const char* what) {
  if (!ok) {
    std::printf("%s\n", what);
    ++failures;
  }
}

void Put(std::string& to, size_t at, uint32_t value, int bytes) {
  for (int i = 0; i < bytes; ++i) {
    to[at + i] = static_cast<char>(value >> (8 * i));
  }
}

void PutEntry(std::string& to, size_t at, uint16_t left, uint16_t right, uint32_t sector,
              uint32_t length, const std::string& name) {
  Put(to, at, left, 2);
  Put(to, at + 2, right, 2);
  Put(to, at + 4, sector, 4);
  Put(to, at + 8, length, 4);
  to[at + 13] = static_cast<char>(name.size());
  to.replace(at + 14, name.size(), name);
}

// A disc whose root folder is at sector 40, with default.xex as the right child of another file.
std::string Disc(size_t partition, const std::string& name) {
  std::string image(partition + 60 * disc::kSector, '\0');
  const size_t head = partition + 32 * disc::kSector;
  image.replace(head, disc::kMagic.size(), disc::kMagic);
  Put(image, head + 20, 40, 4);
  Put(image, head + 24, disc::kSector, 4);
  const size_t root = partition + 40 * disc::kSector;
  PutEntry(image, root, 0, 16, 45, 10, "aaa.pak");
  PutEntry(image, root + 64, 0, 0, 50, 1234, name);
  return image;
}

std::optional<disc::Extent> Find(const std::string& image) {
  std::istringstream stream(image);
  return disc::FindExecutable(stream);
}

}  // namespace

int main() {
  for (const uint64_t partition : {disc::kPartitions[0], disc::kPartitions[1], disc::kPartitions[3]}) {
    const auto found = Find(Disc(partition, "Default.XEX"));
    Check(found && found->offset == partition + 50 * disc::kSector && found->length == 1234,
          "default.xex not found where it is");
  }
  Check(!Find(Disc(0, "another.xex")), "found a file that is not there");
  Check(!Find(""), "accepted an empty file");
  Check(!Find(std::string(200000, 'x')), "accepted a file that is no disc");
  Check(!Find(Disc(0, "default.xex").substr(0, 40 * disc::kSector + 100)), "accepted a cut-off disc");

  std::string loop = Disc(0, "another.xex");
  Put(loop, 40 * disc::kSector + 64, 16, 2);
  Check(!Find(loop), "a folder that points at itself");

  std::string huge = Disc(0, "default.xex");
  Put(huge, 32 * disc::kSector + 24, 0xFFFFFFFF, 4);
  Check(!Find(huge), "accepted a folder of 4 GB");

  std::printf(failures ? "%d checks failed\n" : "All checks passed\n", failures);
  return failures != 0;
}
