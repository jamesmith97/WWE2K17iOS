// c++ -std=c++20 -Imetal-driver -Imetal-driver/tests/stubs metal-driver/made_pipelines.cc metal-driver/tests/made_pipelines_test.cc
#include "made_pipelines.h"

#include <cassert>
#include <cstdio>
#include <filesystem>
#include <fstream>

using Words = std::vector<uint32_t>;

static std::vector<Words> Listed(const char* kind, size_t count) {
  std::vector<Words> found;
  made_pipelines::MakeAgain(kind, count, [&](const Words& words) {
    made_pipelines::Making making(kind, {99, 99});  // Making again adds nothing.
    found.push_back(words);
  });
  return found;
}

int main() {
  const auto folder = std::filesystem::temp_directory_path() / "made_pipelines_test";
  std::filesystem::remove_all(folder);
  std::filesystem::create_directories(folder);
  const auto file = folder / "made-pipelines-1.txt";
  made_pipelines::SetFolder(folder.string());
  assert(Listed("dump", 1).empty());
  { made_pipelines::Making making("dump", {0xABCDEF01}); }
  { made_pipelines::Making making("dump", {0xABCDEF01}); }
  { made_pipelines::Making making("tile", {1, 2}); }
  std::ofstream(file, std::ios::app) << "\ndump 1";  // Cut short.
  { made_pipelines::Making making("dump", {7}); }

  made_pipelines::SetFolder(folder.string());
  assert((Listed("dump", 1) == std::vector<Words>{{7}, {0xABCDEF01}}));
  assert((Listed("tile", 2) == std::vector<Words>{{1, 2}}));
  assert(Listed("tile", 3).empty());
  assert(std::filesystem::exists(file));

  // A start that ended while making them leaves no list for the next one.
  made_pipelines::MakeAgain("tile", 2, [&](const Words&) { assert(!std::filesystem::exists(file)); });
  std::puts("made_pipelines_test passed");
}
