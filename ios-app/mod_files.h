// Mods that replace the game's own files without touching the Game folder. The game is started from
// a second folder made of links: to the mods' files where there are any, to the Game folder's for
// the rest. Free of UIKit, like game_files.h, for tests/mod_files_test.cpp.

#pragma once

#include <algorithm>
#include <filesystem>
#include <map>
#include <set>
#include <string>
#include <system_error>
#include <vector>

namespace mod_files {

namespace fs = std::filesystem;

// Not a mod: the Metal driver's pictures.
inline constexpr const char* kTextures = "textures";
// The game's code is part of the app, so replacing the file does nothing good.
inline constexpr const char* kProgram = "default.xex";

inline std::string Lower(std::string text) {
  for (char& c : text) {
    c = c >= 'A' && c <= 'Z' ? char(c - 'A' + 'a') : c;
  }
  return text;
}

inline bool IsHidden(const fs::path& path) {
  return path.filename().string().starts_with('.');
}

// The files under a folder as paths from there, without hidden ones, in order.
inline std::vector<fs::path> Files(const fs::path& folder) {
  std::vector<fs::path> files;
  std::error_code ec;
  for (fs::recursive_directory_iterator it(folder, ec), end; !ec && it != end; it.increment(ec)) {
    if (IsHidden(it->path())) {
      it.disable_recursion_pending();
    } else if (std::error_code file; it->is_regular_file(file)) {
      files.push_back(it->path().lexically_relative(folder));
    }
  }
  std::sort(files.begin(), files.end());
  return files;
}

// Finds which of the game's files a mod's file is meant for, whatever folders lie around it and
// whatever its case: "Thai/Game/pac/menu/MatchHD.pac", "Thai/pac/menu/matchhd.pac" and just
// "MatchHD.pac" are all pac/menu/MatchHD.pac.
class Index {
 public:
  explicit Index(const fs::path& game) {
    for (const fs::path& file : Files(game)) {
      const std::string path = Lower(file.generic_string());
      if (path != kProgram) {
        paths_.emplace(path, file);
        names_[Lower(file.filename().string())].push_back(file);
      }
    }
  }

  // Empty if there is no such file, or if only the name is given and several files have it.
  fs::path Find(const fs::path& file) const {
    for (std::string path = Lower(file.generic_string());;) {
      if (const auto found = paths_.find(path); found != paths_.end()) {
        return found->second;
      }
      const size_t slash = path.find('/');
      if (slash == std::string::npos) {
        break;
      }
      path.erase(0, slash + 1);
    }
    const auto found = names_.find(Lower(file.filename().string()));
    return found != names_.end() && found->second.size() == 1 ? found->second[0] : fs::path();
  }

 private:
  std::map<std::string, fs::path> paths_;
  std::map<std::string, std::vector<fs::path>> names_;
};

// The mods by name: each folder in the Mods folder that has files, except the one for textures.
inline std::vector<std::string> Names(const fs::path& mods) {
  std::vector<std::string> names;
  std::error_code ec;
  for (fs::directory_iterator it(mods, ec), end; !ec && it != end; it.increment(ec)) {
    const std::string name = it->path().filename().string();
    if (std::error_code folder; it->is_directory(folder) && !IsHidden(it->path()) &&
                                Lower(name) != kTextures && !Files(it->path()).empty()) {
      names.push_back(name);
    }
  }
  std::sort(names.begin(), names.end());
  return names;
}

struct Plan {
  std::map<fs::path, fs::path> files;  // the game's file, and the mod's in its place
  std::vector<std::string> unknown;    // files that are none of the game's
  std::vector<std::string> doubled;    // files left out because a later mod has the same one
};

// What the mods replace. Of two mods with the same file the later by name counts, and a file that
// lies directly in the Mods folder counts before any mod.
inline Plan Match(const fs::path& mods, const std::set<std::string>& off, const Index& index) {
  Plan plan;
  const auto add = [&](const fs::path& file) {
    const fs::path target = index.Find(file);
    if (target.empty()) {
      plan.unknown.push_back(file.generic_string());
      return;
    }
    fs::path& source = plan.files[target];
    if (!source.empty()) {
      plan.doubled.push_back(source.lexically_relative(mods).generic_string());
    }
    source = mods / file;
  };
  for (const std::string& name : Names(mods)) {
    if (!off.contains(name)) {
      for (const fs::path& file : Files(mods / name)) {
        add(name / file);
      }
    }
  }
  std::vector<fs::path> loose;
  std::error_code ec;
  for (fs::directory_iterator it(mods, ec), end; !ec && it != end; it.increment(ec)) {
    if (std::error_code file; it->is_regular_file(file) && !IsHidden(it->path())) {
      loose.push_back(it->path().filename());
    }
  }
  std::sort(loose.begin(), loose.end());
  std::for_each(loose.begin(), loose.end(), add);
  return plan;
}

// Makes the folder of links anew. A folder of the game without replaced files is one link.
inline bool Link(const fs::path& game, const Plan& plan, const fs::path& view) {
  std::error_code ec;
  fs::remove_all(view, ec);
  std::set<fs::path> opened{fs::path()};  // the folders that have replaced files
  for (const auto& [file, source] : plan.files) {
    for (fs::path folder = file.parent_path(); !folder.empty(); folder = folder.parent_path()) {
      opened.insert(folder);
    }
  }
  for (const fs::path& folder : opened) {  // in order, so an outer folder comes first
    const fs::path from = folder.empty() ? game : game / folder;
    const fs::path to = folder.empty() ? view : view / folder;
    if (!fs::create_directories(to, ec) || ec) {
      return false;
    }
    fs::directory_iterator it(from, ec);
    for (const fs::directory_iterator end; !ec && it != end; it.increment(ec)) {
      const fs::path path = folder / it->path().filename();
      if (opened.contains(path)) {
        continue;
      }
      const auto replaced = plan.files.find(path);
      std::error_code made;
      fs::create_symlink(replaced == plan.files.end() ? it->path() : replaced->second, view / path,
                         made);
      if (made) {
        return false;
      }
    }
    if (ec) {
      return false;
    }
  }
  return true;
}

}  // namespace mod_files
