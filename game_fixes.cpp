// WWE 2K17: game-specific host code.
//
// Every address belongs to default.xex 0.0.0.1 (title 545408BA, media 4F44F525),
// as pinned in disc-manifest.json.

#include "wwe2k17_pch.h"

#include <sched.h>
#include <time.h>

#include <atomic>
#include <bit>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstring>

#include <rex/logging/log_category.h>

namespace {

uint32_t LoadWord(const uint8_t* base, uint32_t address) {
  uint32_t value;
  std::memcpy(&value, base + address, sizeof(value));
  return __builtin_bswap32(value);
}

void StoreWord(uint8_t* base, uint32_t address, uint32_t value) {
  value = __builtin_bswap32(value);
  std::memcpy(base + address, &value, sizeof(value));
}

}  // namespace

// Whether the game's scenes keep the multisampling they ask for. The app's settings change it at
// any time.
std::atomic<bool> g_scene_multisampling{true};

// How dark the shadows are: the light left in a full shadow is raised to this power, so 1 is as the
// game has it, more is darker, and 0 is no shadows. How wide their edges are blurred, against the
// game's own. The app's settings change both at any time.
std::atomic<float> g_shadow_strength{1.0f};
std::atomic<float> g_shadow_softness{1.0f};

// Draw-list command that chooses the scene's multisampling: +16 in the command is 0 for none, 1
// for 2x, 2 for 4x. The game asks for 4x in entrances and changes between the three in matches. The
// console's 10 MB of EDRAM holds a multisampled 1280x720 only in parts, so the game draws the scene
// twice for 2x and four times for 4x (the tables at 82062890 and 82062F90), which made it the
// costliest part of a frame. Without multisampling it is one part, a case the game uses itself.
//
// The choice goes to +320 of the display object at 8378FFF8. When it differs from what the render
// target was made with, sub_82A55A50 makes a new one at the end of the frame.
REX_EXTERN(__imp__sub_82A64C60);
REX_HOOK_RAW(sub_82A64C60) {
  constexpr uint32_t kDisplay = 0x8378FFF8;
  constexpr uint32_t kMultisampling = 320;
  __imp__sub_82A64C60(ctx, base);
  const uint32_t field = LoadWord(base, kDisplay) + kMultisampling;
  const uint32_t asked = LoadWord(base, field);
  const uint32_t given = g_scene_multisampling.load(std::memory_order_relaxed) ? asked : 0;
  if (given != asked) {
    StoreWord(base, field, given);
  }
  static std::atomic<uint32_t> last{UINT32_MAX};
  if (last.exchange(asked << 8 | given, std::memory_order_relaxed) != (asked << 8 | given)) {
    REXLOG_INFO("Scene multisampling: the game asks for {}x, gets {}x", 1u << (asked & 3),
                1u << (given & 3));
  }
}

// The game's shadow object (8274D6D8 fills it from the arena's "ShadowRate" and "SelfShadowRate")
// draws two 512x512 maps a frame: the wrestlers' shadows on the ring and those on their own bodies.
// 8274E9B8 passes the rate of either to the shaders here, in f1: 0.2 for the ring and 0.7 for
// bodies in a RAW match. The shaders take that share of the light away.
REX_EXTERN(__imp__sub_82AC26C8);
REX_HOOK_RAW(sub_82AC26C8) {
  const float strength = g_shadow_strength.load(std::memory_order_relaxed);
  if (strength != 1.0f && ctx.f1.f64 > 0.0) {
    const float light = 1.0f - std::fmin(static_cast<float>(ctx.f1.f64), 1.0f);
    ctx.f1.f64 = strength > 0.0f ? 1.0f - std::pow(light, strength) : 0.0f;
  }
  __imp__sub_82AC26C8(ctx, base);
}

// Draws both shadow maps and blurs them.
REX_EXTERN(__imp__sub_82750D20);
REX_HOOK_RAW(sub_82750D20) {
  if (g_shadow_strength.load(std::memory_order_relaxed) > 0.0f) {
    __imp__sub_82750D20(ctx, base);
  }
}

// Gives a model its shadow values, then chooses its shaders: 1 for those with shadows, 0 for those
// without, which the game uses itself while a scene has its shadows off. A choice made by an outer
// call stays.
REX_EXTERN(sub_82A54DC0);
REX_EXTERN(sub_82A54E50);
REX_EXTERN(__imp__sub_8274F978);
REX_HOOK_RAW(sub_8274F978) {
  constexpr uint32_t kDisplay = 0x8378FFF8;
  if (g_shadow_strength.load(std::memory_order_relaxed) > 0.0f) {
    __imp__sub_8274F978(ctx, base);
    return;
  }
  const auto model = ctx.r3;
  ctx.r3.u64 = LoadWord(base, kDisplay);
  sub_82A54DC0(ctx, base);
  if (ctx.r3.u32 != 0) {
    return;
  }
  ctx.r3 = model;
  __imp__sub_8274F978(ctx, base);
  ctx.r3.u64 = LoadWord(base, kDisplay);
  ctx.r4.u64 = 0;
  sub_82A54E50(ctx, base);
}

// Works out where the blur of a shadow map takes its samples: four pairs of offsets go to r6, their
// weights to r7.
REX_EXTERN(__imp__sub_8274E2F0);
REX_HOOK_RAW(sub_8274E2F0) {
  const uint32_t offsets = ctx.r6.u32;
  __imp__sub_8274E2F0(ctx, base);
  const float softness = g_shadow_softness.load(std::memory_order_relaxed);
  if (softness == 1.0f) {
    return;
  }
  for (uint32_t address = offsets; address < offsets + 32; address += 4) {
    StoreWord(base, address,
              std::bit_cast<uint32_t>(std::bit_cast<float>(LoadWord(base, address)) * softness));
  }
}

// The XDK Direct3D library waits for the GPU (ring buffer space, fences) in loops that call
// sub_82B80C30 with a wait record that sub_82B80B38 set up (+0 device, +4 reason, +20 start
// timebase). It pauses with 32 db16cyc instructions (about 2,000 cycles on the console), checks
// for a GPU hang, and returns 1 to keep waiting. The pause translates to nothing, so the render
// thread spun a whole core while it waited for the renderer's command thread (the same check as
// Prototype 2's sub_82C73C08 and NFS Most Wanted's sub_825A5B20). Most of that time is the
// ring-buffer wait in sub_82B84700 pacing frames: in the menus the GPU command thread was 3%
// busy while the render thread waited about 16 ms a frame. A check that says "keep waiting"
// yields during the first millisecond of a wait, so short waits end as soon as the GPU catches
// up, and sleeps 0.1 ms at a time after that.
REX_EXTERN(__imp__sub_82B80C30);
REX_HOOK_RAW(sub_82B80C30) {
  using Clock = std::chrono::steady_clock;
  thread_local uint32_t wait_record = 0;
  thread_local uint32_t wait_started_tb = 0;
  thread_local Clock::time_point wait_started;
  const uint32_t record = ctx.r3.u32;
  __imp__sub_82B80C30(ctx, base);
  if (ctx.r3.u32 == 0) {
    return;
  }
  const uint32_t started_tb = LoadWord(base, record + 20);
  const auto now = Clock::now();
  if (record != wait_record || started_tb != wait_started_tb) {
    wait_record = record;
    wait_started_tb = started_tb;
    wait_started = now;
  }
  if (now - wait_started < std::chrono::milliseconds(1)) {
    sched_yield();
  } else {
    const timespec pause = {0, 100000};
    nanosleep(&pause, nullptr);
  }
}
