// Where a frame's GPU time goes: times every render, compute and blit pass of one frame in each
// report period with the GPU's own timestamps, and writes the costliest kinds to the log. Passes are
// caught where a command buffer starts them, so the renderer, the presenter and what the presenter
// calls are all in it.

#pragma once

namespace pass_timing {

// With any id<MTLCommandBuffer>, before its first pass. Only the first call does anything.
void Watch(void* command_buffer);

// At every presented frame, on the renderer's command thread. With `report`, writes what the last
// timed frame took and times the next.
void OnFrame(bool report);

}  // namespace pass_timing
