// What every thread was at while the picture stood still. "A frame took 385 ms" says that nothing was
// busy, not what the game waited for; this writes it to the log.

#pragma once

namespace stall_trace {

// At every presented frame. The first call starts the thread that watches for the next one.
void OnFrame();

}  // namespace stall_trace
