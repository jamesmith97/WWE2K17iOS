// Whether the app has the screen. iOS refuses GPU work from an app in the background: what it was to
// draw is lost, the renderer's fences may never be reached, and after a few refusals the GPU ignores
// the app for good, so the picture stays frozen once the player is back. The app keeps the flag
// (ios-app/guest_hooks.mm); without one, as on macOS, nothing ever pauses.

#pragma once

#include <dlfcn.h>

#include <atomic>
#include <chrono>
#include <cstdint>
#include <thread>

namespace host_pause {

using Clock = std::chrono::steady_clock;

inline std::atomic<Clock::rep> g_resumed{0};

inline bool Paused() {
  static const auto* const flag =
      static_cast<const std::atomic<int>*>(dlsym(RTLD_DEFAULT, "rex_host_gpu_paused"));
  return flag && flag->load(std::memory_order_acquire) != 0;
}

// Holds the renderer's command thread while the app is away. Milliseconds held, 0 for none.
inline int64_t Wait() {
  if (!Paused()) {
    return 0;
  }
  const auto start = Clock::now();
  while (Paused()) {
    std::this_thread::sleep_for(std::chrono::milliseconds(10));
  }
  const auto now = Clock::now();
  g_resumed.store(now.time_since_epoch().count(), std::memory_order_release);
  return std::chrono::duration_cast<std::chrono::milliseconds>(now - start).count() + 1;
}

// Paused, or was a moment ago: a wait for the GPU that ran out says nothing about the GPU.
inline bool Recent() {
  const Clock::rep resumed = g_resumed.load(std::memory_order_acquire);
  return Paused() ||
         (resumed && Clock::now() - Clock::time_point(Clock::duration(resumed)) <
                         std::chrono::seconds(2));
}

}  // namespace host_pause
