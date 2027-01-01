// Checks ios-app/game_files.h: unpacks a small made-up disc and checks the files.
//   c++ -std=c++20 tests/game_files_test.cpp -lz -o /tmp/game_files_test && /tmp/game_files_test

#include "../ios-app/game_files.h"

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

void PutEntry(std::string& to, size_t at, uint16_t right, uint32_t sector, uint32_t length,
              bool folder, const std::string& name) {
  Put(to, at + 2, right, 2);
  Put(to, at + 4, sector, 4);
  Put(to, at + 8, length, 4);
  to[at + 12] = folder ? 0x10 : 0;
  to[at + 13] = static_cast<char>(name.size());
  to.replace(at + 14, name.size(), name);
}

// default.xex, an empty file, and media/deep.pak after everything else.
std::string Disc(const std::string& folder = "media") {
  std::string image(60 * disc::kSector, '\0');
  image.replace(32 * disc::kSector, disc::kMagic.size(), disc::kMagic);
  Put(image, 32 * disc::kSector + 20, 40, 4);
  Put(image, 32 * disc::kSector + 24, disc::kSector, 4);
  const size_t root = 40 * disc::kSector;
  PutEntry(image, root, 16, 45, 5, false, "default.xex");
  PutEntry(image, root + 64, 32, 0, 0, false, "empty.bin");
  PutEntry(image, root + 128, 0, 50, disc::kSector, true, folder);
  PutEntry(image, 50 * disc::kSector, 0, 55, 3000, false, "deep.pak");
  image.replace(45 * disc::kSector, 5, "XEX2!");
  image.replace(55 * disc::kSector, 3000, std::string(3000, 'd'));
  return image;
}

std::optional<disc::Contents> List(const std::string& image) {
  std::istringstream stream(image);
  return disc::List(stream);
}

std::string Read(const std::filesystem::path& path) {
  std::ifstream in(path, std::ios::binary);
  return {std::istreambuf_iterator<char>(in), {}};
}

}  // namespace

int main() {
  namespace fs = std::filesystem;
  const std::string image = Disc();
  const auto contents = List(image);
  Check(contents && contents->files.size() == 3 && contents->bytes == 3005, "the list of files");
  Check(contents && contents->needed == 55 * disc::kSector + 3000, "the size the image needs");
  const std::string cut = image.substr(0, 48 * disc::kSector);
  const auto short_contents = List(cut);
  Check(short_contents && short_contents->needed > cut.size(), "missed a folder past the end");
  Check(!List(Disc("..")), "accepted a folder that leaves the game's folder");
  if (!contents) {
    return 1;
  }

  const fs::path place = fs::temp_directory_path() / "game_files_test";
  fs::remove_all(place);
  fs::create_directories(place);
  const fs::path folder = place / "Game";
  const fs::path list = place / "list.txt";
  const auto go_on = [](uint64_t, uint64_t) { return true; };
  const auto stop = [](uint64_t, uint64_t) { return false; };
  std::istringstream stream(image);
  using game_files::Unpacking;
  Check(game_files::Unpack(stream, *contents, folder, list, stop) == Unpacking::kStopped &&
            fs::is_empty(place), "left something after stopping");
  std::istringstream short_stream(cut);
  Check(game_files::Unpack(short_stream, *contents, folder, list, go_on) == Unpacking::kReadFailed &&
            !fs::exists(folder), "unpacked a cut-off disc");
  Check(game_files::Unpack(stream, *contents, folder, list, go_on) == Unpacking::kDone, "unpacking");
  Check(Read(folder / "default.xex") == "XEX2!", "default.xex");
  Check(Read(folder / "media/deep.pak") == std::string(3000, 'd'), "a file in a folder");
  Check(fs::exists(folder / "empty.bin"), "an empty file");

  const auto records = game_files::ReadList(list);
  Check(records.size() == 3, "the written list");
  auto check = game_files::Compare(folder, records, go_on);
  Check(check.finished && check.missing.empty() && check.changed.empty(), "good files");
  std::ofstream(folder / "media/deep.pak", std::ios::binary) << std::string(3000, 'x');
  check = game_files::Compare(folder, records);
  Check(check.changed.empty(), "sizes only");
  check = game_files::Compare(folder, records, go_on);
  Check(check.changed.size() == 1 && check.changed[0] == "media/deep.pak", "a changed file");
  fs::remove(folder / "empty.bin");
  check = game_files::Compare(folder, records);
  Check(check.missing.size() == 1 && check.missing[0] == "empty.bin", "a missing file");
  Check(!game_files::Compare(folder, records, stop).finished, "stopping a check");
  fs::remove_all(place);

  std::printf(failures ? "%d checks failed\n" : "game files: ok\n", failures);
  return failures != 0;
}
