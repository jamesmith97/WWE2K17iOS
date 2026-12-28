// Checks ios-app/mod_files.h on a small made-up game.
//   c++ -std=c++20 tests/mod_files_test.cpp -o /tmp/mod_files_test && /tmp/mod_files_test

#include "../ios-app/mod_files.h"

#include <cstdio>
#include <fstream>
#include <iterator>

namespace {

namespace fs = std::filesystem;

int failures = 0;

void Check(bool ok, const char* what) {
  if (!ok) {
    std::printf("%s\n", what);
    ++failures;
  }
}

void Write(const fs::path& path, const std::string& text) {
  fs::create_directories(path.parent_path());
  std::ofstream(path, std::ios::binary) << text;
}

std::string Read(const fs::path& path) {
  std::ifstream in(path, std::ios::binary);
  return {std::istreambuf_iterator<char>(in), {}};
}

}  // namespace

int main() {
  const fs::path root = fs::temp_directory_path() / "mod_files_test";
  fs::remove_all(root);
  const fs::path game = root / "Game";
  const fs::path mods = root / "Mods";
  const fs::path view = root / "view";
  for (const char* file : {"default.xex", "pac/menu/MatchHD.pac", "pac/menu/LoadHD.pac",
                           "pac/string.pac", "sound/a.pck", "pac/ch/ch1.pac", "one/same.bin",
                           "two/same.bin"}) {
    Write(game / file, "game");
  }

  Check(mod_files::Names(mods).empty(), "names without a Mods folder");
  Check(mod_files::Match(mods, {}, mod_files::Index(game)).files.empty(), "no Mods folder");

  Write(mods / "textures/0123456789abcdef.png", "picture");
  Write(mods / "ภาษาไทย/pac/menu/matchhd.pac", "thai");
  Write(mods / "ภาษาไทย/Game/pac/string.pac", "thai");
  Write(mods / "ภาษาไทย/readme.txt", "text");
  Write(mods / "ภาษาไทย/.DS_Store", "x");
  Write(mods / "ภาษาไทย/default.xex", "thai");
  Write(mods / "ก่อน/LoadHD.pac", "before");
  Write(mods / "ก่อน/MatchHD.pac", "before");
  Write(mods / "ก่อน/same.bin", "before");
  Write(mods / "ch1.pac", "loose");
  fs::create_directories(mods / "empty");

  const mod_files::Index index(game);
  Check(mod_files::Names(mods) == std::vector<std::string>{"ก่อน", "ภาษาไทย"}, "names");
  const auto plan = mod_files::Match(mods, {}, index);
  Check(plan.files.size() == 4, "number of replaced files");
  Check(plan.unknown == std::vector<std::string>{"ก่อน/same.bin", "ภาษาไทย/default.xex",
                                                 "ภาษาไทย/readme.txt"}, "unknown files");
  Check(plan.doubled == std::vector<std::string>{"ก่อน/MatchHD.pac"}, "doubled files");

  // Twice, as the folder is made anew at every start.
  for (int i = 0; i < 2; ++i) {
    Check(mod_files::Link(game, plan, view), "linking");
    Check(Read(view / "pac/menu/MatchHD.pac") == "thai", "a mod's file, in the game's spelling");
    Check(Read(view / "pac/menu/LoadHD.pac") == "before", "a file without its folders");
    Check(Read(view / "pac/string.pac") == "thai", "a file under a Game folder");
    Check(Read(view / "pac/ch/ch1.pac") == "loose", "a loose file");
    Check(Read(view / "default.xex") == "game", "the program");
    Check(Read(view / "sound/a.pck") == "game", "a file of the game");
    Check(fs::is_symlink(view / "sound"), "an untouched folder is one link");
    Check(mod_files::Files(view / "pac").size() == 4, "nothing more and nothing less");
  }
  Check(Read(game / "pac/menu/MatchHD.pac") == "game", "the game's own file stays");

  const auto fewer = mod_files::Match(mods, {"ภาษาไทย"}, index);
  Check(fewer.files.size() == 3 && mod_files::Link(game, fewer, view), "a mod turned off");
  Check(Read(view / "pac/menu/MatchHD.pac") == "before" && Read(view / "pac/string.pac") == "game",
        "the files of a mod turned off");
  Check(!mod_files::Link(game, plan, root / "Game/default.xex/view"), "a folder that cannot be made");
  Check(mod_files::Files(game).size() == 8, "the game's files are all there");

  fs::remove_all(root);
  std::printf(failures ? "%d checks failed\n" : "mod files: all checks passed\n", failures);
  return failures != 0;
}
