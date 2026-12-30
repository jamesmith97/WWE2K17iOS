#include "made_pipelines.h"

#include <filesystem>
#include <format>
#include <fstream>
#include <mutex>
#include <set>
#include <sstream>

#include <rex/logging/log_category.h>

namespace made_pipelines {
namespace {

// Change the number when the meaning of the words changes.
constexpr const char* kFileName = "made-pipelines-1.txt";

std::mutex g_mutex;
std::filesystem::path g_file;
std::set<std::string> g_listed;
thread_local bool t_making_again = false;

uint32_t Checksum(const std::string& text) {
  uint32_t sum = 2166136261u;
  for (const char c : text) {
    sum = (sum ^ uint8_t(c)) * 16777619u;
  }
  return sum;
}

// Where the list is while its pipelines are made. Found at a start, it means the last one ended there.
std::filesystem::path Aside(std::filesystem::path file) {
  file += ".busy";
  return file;
}

std::string Line(const char* kind, const std::vector<uint32_t>& words) {
  std::string line = kind;
  for (const uint32_t word : words) {
    line += std::format(" {:x}", word);
  }
  return line;
}

double MillisecondsSince(std::chrono::steady_clock::time_point begin) {
  return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - begin).count();
}

}  // namespace

void SetFolder(const std::string& folder, std::span<const char* const> known) {
  std::lock_guard lock(g_mutex);
  g_file = std::filesystem::path(folder) / kFileName;
  g_listed.clear();
  std::error_code error;
  if (!std::filesystem::remove(Aside(g_file), error)) {
    g_listed.insert(known.begin(), known.end());
  }
  std::ifstream file(g_file);
  std::string text;
  while (std::getline(file, text)) {
    // A line cut short, by the app's end, does not match its checksum.
    const size_t end = text.rfind(" #");
    if (end == std::string::npos) {
      continue;
    }
    const std::string line = text.substr(0, end);
    if (text.substr(end + 2) == std::format("{:08x}", Checksum(line))) {
      g_listed.insert(line);
    }
  }
}

Making::Making(const char* kind, std::vector<uint32_t> words)
    : kind_(kind), words_(std::move(words)), begin_(std::chrono::steady_clock::now()) {}

Making::~Making() {
  if (t_making_again) {
    return;
  }
  const std::string line = Line(kind_, words_);
  REXGPU_INFO("Metal: made a pipeline while drawing in {:.1f} ms: {}", MillisecondsSince(begin_), line);
  std::lock_guard lock(g_mutex);
  if (g_file.empty() || !g_listed.insert(line).second) {
    return;
  }
  // The line break comes first, so that a line cut short does not spoil this one.
  std::ofstream(g_file, std::ios::app) << std::format("\n{} #{:08x}", line, Checksum(line));
}

void MakeAgain(const char* kind, size_t word_count,
               const std::function<void(const std::vector<uint32_t>&)>& make) {
  const auto begin = std::chrono::steady_clock::now();
  std::vector<std::vector<uint32_t>> all;
  std::filesystem::path file, aside;
  {
    std::lock_guard lock(g_mutex);
    file = g_file;
    for (const std::string& line : g_listed) {
      std::istringstream text(line);
      std::string name;
      text >> name;
      if (name != kind) {
        continue;
      }
      std::vector<uint32_t> words;
      uint32_t word;
      while (text >> std::hex >> word) {
        words.push_back(word);
      }
      if (words.size() == word_count) {
        all.push_back(std::move(words));
      }
    }
  }
  if (all.empty()) {
    return;
  }
  // Out of the way meanwhile: were a listed pipeline to end the app, the next start would do without.
  aside = Aside(file);
  std::error_code error;
  std::filesystem::rename(file, aside, error);
  const bool had_file = !error;
  if (!had_file) {
    std::ofstream{aside};
  }
  t_making_again = true;
  for (const std::vector<uint32_t>& words : all) {
    make(words);
  }
  t_making_again = false;
  if (had_file) {
    std::filesystem::rename(aside, file, error);
  } else {
    std::filesystem::remove(aside, error);
  }
  REXGPU_INFO("Metal: made {} pipelines of kind {} ahead of time in {:.0f} ms", all.size(), kind,
         MillisecondsSince(begin));
}

}  // namespace made_pipelines
