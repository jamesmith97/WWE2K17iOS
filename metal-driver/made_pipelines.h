// The pipelines XeniOS makes by itself for moving pictures in and out of the console's fast memory.
// It makes each at its first use, on the thread that draws, so the first scene that needs a few new
// ones stops for a moment. This keeps a list of those made, in a file, for making them all at the
// next start (transfer-encoder.patch, resolve-encoder.patch).

#pragma once

#include <chrono>
#include <cstdint>
#include <functional>
#include <span>
#include <string>
#include <vector>

namespace made_pipelines {

// The folder of the list, and pipelines to list from the start. Before the first pipeline.
void SetFolder(const std::string& folder, std::span<const char* const> known = {});

// Put in the scope that makes a pipeline: at the scope's end, logs the time that took and adds the
// pipeline to the list. `words` are all it takes to make it again.
class Making {
 public:
  Making(const char* kind, std::vector<uint32_t> words);
  ~Making();
  Making(const Making&) = delete;
  Making& operator=(const Making&) = delete;

 private:
  const char* kind_;
  std::vector<uint32_t> words_;
  std::chrono::steady_clock::time_point begin_;
};

// Calls `make` with the words of each listed pipeline of the kind that has `word_count` of them.
void MakeAgain(const char* kind, size_t word_count,
               const std::function<void(const std::vector<uint32_t>&)>& make);

}  // namespace made_pipelines
