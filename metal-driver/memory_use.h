// Where the app's memory goes, for the log.

#pragma once

#include <atomic>
#include <cstddef>

namespace memory_use {

// Kept by XeniOS's heap pool (heap-pool.patch): what the heaps of the game's textures take from the
// system, and how much of that textures use.
inline std::atomic<size_t> texture_heaps{0};
inline std::atomic<size_t> textures_in_heaps{0};

// Logs it, at most twice a minute. The work is done on a thread of its own.
void Report();

}  // namespace memory_use
