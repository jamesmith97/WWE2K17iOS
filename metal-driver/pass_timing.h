// Where a frame's GPU time goes: times the render passes of one frame in every report period with
// the GPU's own timestamps, and writes the costliest kinds to the log. Used by the renderer's
// command thread only. Passes are MTLRenderPassDescriptor objects.

#pragma once

namespace pass_timing {

// Around the creation of a pass's encoder. `rows` is how far down the draw that begins it reaches,
// 0 if not known.
void Attach(void* pass, unsigned rows);
void Detach(void* pass);

// At every presented frame. With `report`, writes what the last timed frame took and times the next.
void OnFrame(bool report);

}  // namespace pass_timing
