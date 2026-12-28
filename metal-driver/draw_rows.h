// How many rows the last draw can reach, for the clears that leave the scissor open to 8192 rows. The
// render target cache works it out from the rectangle's corners (render-target-cache.patch) and the
// command processor starts its passes no taller than that (command-processor.patch). Without it, a
// clear of a 64x64 picture loads and stores a render target of 80x8192. Later XeniOS versions do the
// same with RenderTargetCache::last_update_height_used.

#pragma once

#include <cstdint>

namespace draw_rows {

// UINT32_MAX where the rows are not known. Only the renderer's command thread uses it.
inline uint32_t g_last = UINT32_MAX;

// Whether three corners in window space make a rectangle with sides along the axes, so that the fourth
// one, which the console works out, is no lower than they are.
inline bool AlongAxes(const float* x, const float* y) {
  for (int i = 0; i < 3; ++i) {
    const int a = (i + 1) % 3, b = (i + 2) % 3;
    if ((x[i] == x[a] && y[i] == y[b]) || (x[i] == x[b] && y[i] == y[a])) {
      return true;
    }
  }
  return false;
}

}  // namespace draw_rows
