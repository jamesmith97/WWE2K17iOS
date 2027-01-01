// WWE 2K17: game-specific host code.
//
// Every address belongs to default.xex 0.0.0.1 (title 545408BA, media 4F44F525),
// as pinned in disc-manifest.json.

#include "wwe2k17_pch.h"

#include "body_status.h"
#include "hair_swing.h"
#include "roster_slots.h"

#include <sched.h>
#include <time.h>

#include <algorithm>
#include <atomic>
#include <bit>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <mutex>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

#include <rex/logging/log_category.h>

namespace {

int32_t LoadHalf(const uint8_t* base, uint32_t address) {
  return static_cast<int16_t>(base[address] << 8 | base[address + 1]);
}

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
// any time; turned on, it starts with the next scene.
std::atomic<bool> g_scene_multisampling{true};

// How dark the shadows are: the light left in a full shadow is raised to this power, so 1 is as the
// game has it, more is darker, and 0 is no shadows. How wide their edges are blurred, against the
// game's own. The app's settings change both at any time.
std::atomic<float> g_shadow_strength{1.0f};
std::atomic<float> g_shadow_softness{1.0f};

// The share of the crowd to draw, 0 to 1.
std::atomic<float> g_crowd_share{1.0f};

std::atomic<bool> g_body_status{true};

// How often a hit draws blood, against the game's own chance.
std::atomic<float> g_blood_rate{4.0f};

// How the wrestlers' hair swings: 1 as the game has it, less is softer (hair_swing.h).
std::atomic<float> g_hair_softness{0.45f};

// The Metal driver's functions for blood on the ring's mat (metal-driver/texture_mods.mm): the place
// in the ring, the kind (0 a drip, 1 a hit, 2 a burst) and a seed. The app sets them once the driver
// is loaded. Null when not wanted.
std::atomic<void (*)(float, float, uint32_t, uint32_t)> g_spill_blood{nullptr};
std::atomic<void (*)()> g_clean_mat{nullptr};

namespace {
void KeepBloodAfterMatch(const PPCContext& caller, uint8_t* base);
}  // namespace

// Prepares a frame for the scene mode at +16 of the object in 83764A78. The mode sets the
// multisampling and the steps that go with it: 0 is none and no steps; 1 and 2 are 2x and 4x in a
// plain scene; 3 and 4, 5 and 6, and 7 and 8 are 2x and 4x with other steps. The console's 10 MB of
// EDRAM holds a multisampled 1280x720 only in parts, so the game draws the scene twice for 2x and
// four times for 4x (the tables at 82062890 and 82062F90), which made it the costliest part of a
// frame. The game itself falls from 2 to 1 to 0 when the GPU is behind (8274A758).
//
// The multisampling can't be taken away on its own: the steps clear and resolve render targets that
// exist only with it, and without them the clear (82AD9958) reads a null surface. So this chooses
// another of the game's modes: 0 for a plain scene, and 2x with the same steps for the others. The
// game sets the mode again with the next scene, so putting multisampling back waits for that.
REX_EXTERN(__imp__sub_8274AA08);
REX_HOOK_RAW(sub_8274AA08) {
  constexpr uint32_t kMode = 16;
  const uint32_t field = ctx.r3.u32 + kMode;
  const uint32_t asked = LoadWord(base, field);
  uint32_t given = asked;
  if (!g_scene_multisampling.load(std::memory_order_relaxed)) {
    if (asked == 1 || asked == 2) {
      given = 0;
    } else if (asked == 4 || asked == 6 || asked == 8) {
      given = asked - 1;
    }
  }
  if (given != asked) {
    StoreWord(base, field, given);
  }
  static std::atomic<uint32_t> last{UINT32_MAX};
  if (last.exchange(asked << 8 | given, std::memory_order_relaxed) != (asked << 8 | given)) {
    REXLOG_INFO("Scene mode: the game asks for {}, gets {}", asked, given);
  }
  KeepBloodAfterMatch(ctx, base);
  __imp__sub_8274AA08(ctx, base);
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

// Leaves out part of the crowd of one type while it is drawn. The game draws each person with a call
// of its own. It keeps two copies of the seats, 122,972 bytes each: one to draw from, whose index is
// at 835654B4, and one that another thread fills. In a copy, +4 points to the number of people of
// each of 20 types, and +61452 holds a word for each of up to 768 seats of each type, whose top bit
// hides the person.
class CrowdThinning {
 public:
  CrowdThinning(uint8_t* base, uint32_t type) : base_(base) {
    constexpr uint32_t kSeats = 768;
    const float share = g_crowd_share.load(std::memory_order_relaxed);
    if (share >= 1.0f || type >= 20) {
      return;
    }
    const uint32_t copy = 0x833947C0 + (LoadWord(base, 0x835654B4) & 1) * 122972;
    const uint32_t counts = LoadWord(base, copy + 4);
    if (counts == 0) {
      return;
    }
    first_ = copy + 61452 + type * kSeats * 4;
    const uint32_t count = std::min(LoadWord(base, counts + type * 4), kSeats);
    saved_.resize(count);
    std::memcpy(saved_.data(), base + first_, count * 4);
    for (uint32_t seat = 0; seat < count; ++seat) {
      // The same people every frame, without a pattern in the rows.
      uint32_t hash = (type * kSeats + seat + 1) * 0x9E3779B1u;
      hash = (hash ^ hash >> 15) * 0x85EBCA77u;
      if (static_cast<float>(hash >> 16) >= share * 65536.0f) {
        const uint32_t address = first_ + seat * 4;
        StoreWord(base, address, LoadWord(base, address) | 0x80000000u);
      }
    }
  }
  ~CrowdThinning() {
    if (!saved_.empty()) {
      std::memcpy(base_ + first_, saved_.data(), saved_.size() * 4);
    }
  }
  CrowdThinning(const CrowdThinning&) = delete;
  CrowdThinning& operator=(const CrowdThinning&) = delete;

 private:
  uint8_t* base_;
  uint32_t first_ = 0;
  std::vector<uint32_t> saved_;
};

// Draws the people of type r4 as models.
REX_EXTERN(__imp__sub_824A7C88);
REX_HOOK_RAW(sub_824A7C88) {
  const CrowdThinning thinning(base, ctx.r4.u32);
  __imp__sub_824A7C88(ctx, base);
}

// Draws the people of type r3 as flat pictures.
REX_EXTERN(__imp__sub_824A28E0);
REX_HOOK_RAW(sub_824A28E0) {
  const CrowdThinning thinning(base, ctx.r3.u32);
  __imp__sub_824A28E0(ctx, base);
}

// Draws the whole crowd with its signs. The game leaves it out itself in some scenes.
REX_EXTERN(__imp__sub_824A8E60);
REX_HOOK_RAW(sub_824A8E60) {
  if (g_crowd_share.load(std::memory_order_relaxed) > 0.0f) {
    __imp__sub_824A8E60(ctx, base);
  }
}

// The chance, in percent, that a hit draws blood is the sum of two: one by the health left in the
// head (r3: 0 above 64% of it, 1 down to 30%, 2 below, 3 with none left), which is 0, 1, 5 and 40,
// and one by the kind of attack, which is 10 for four kinds and 0 for the rest. Only 82641ED8 asks.
void RaiseBloodChance(PPCContext& ctx) {
  const float rate = g_blood_rate.load(std::memory_order_relaxed);
  ctx.r3.s64 = static_cast<int64_t>(static_cast<float>(ctx.r3.s32) * rate);
}

REX_EXTERN(__imp__sub_824AA8C8);
REX_HOOK_RAW(sub_824AA8C8) {
  __imp__sub_824AA8C8(ctx, base);
  RaiseBloodChance(ctx);
}

REX_EXTERN(__imp__sub_824AA938);
REX_HOOK_RAW(sub_824AA938) {
  __imp__sub_824AA938(ctx, base);
  RaiseBloodChance(ctx);
}

// Shows the cuts of blood level r4 on a wrestler's face, or the stains of that level on the body part
// in r5. 0 takes them all away. A level adds to those before it, and in a match they come one by one.
// But the scene after a match takes all away and then asks for the last level alone (82287E08 and
// 82288830), which left a badly cut face nearly clean. So this always shows the levels below as well.
template <typename Show>
static void ShowLevelsUpTo(PPCContext& ctx, uint8_t* base, Show show) {
  const auto face = ctx.r3, level = ctx.r4, part = ctx.r5;
  if (level.u32 <= 3) {
    for (uint32_t below = 1; below < level.u32; ++below) {
      ctx.r4.u64 = below;
      show(ctx, base);
      ctx.r3 = face;
      ctx.r5 = part;
    }
    ctx.r4 = level;
  }
  show(ctx, base);
}

REX_EXTERN(__imp__sub_824D9350);
REX_HOOK_RAW(sub_824D9350) { ShowLevelsUpTo(ctx, base, __imp__sub_824D9350); }

REX_EXTERN(__imp__sub_824D9400);
REX_HOOK_RAW(sub_824D9400) { ShowLevelsUpTo(ctx, base, __imp__sub_824D9400); }

namespace {
// A wrestler's swinging strands: hair, but also beards, mask tails, belts and coats. Up to 16 of
// them follow each other at +3840, 1696 bytes each, with their count at +3824. A strand has the
// number of its model at +4, the bone it hangs from at +16, and the values in use from +1632 on.
constexpr uint32_t kStrandCount = 3824;
constexpr uint32_t kStrands = 3840;
constexpr uint32_t kStrandSize = 1696;
constexpr uint32_t kDrag = 1636;
constexpr uint32_t kGravity = 1640;
constexpr uint32_t kPull = 1656;

float LoadFloat(const uint8_t* base, uint32_t address) {
  return std::bit_cast<float>(LoadWord(base, address));
}

// Whether the strand hangs from the head, by the name of the bone. The model gives a bone by its
// number with the function at +12 of its table, as 82491110 asks it.
bool OnHead(const PPCContext& caller, uint8_t* base, uint32_t wrestler, uint32_t strand) {
  constexpr std::string_view kHead = "Bip Head";
  constexpr uint32_t kMainModel = 100;
  const uint32_t number = LoadWord(base, strand + 4);
  const uint32_t bone = LoadWord(base, strand + 16);
  uint32_t model = 0;
  if (number == kMainModel) {
    const uint32_t body = LoadWord(base, wrestler + 32140);
    model = body ? LoadWord(base, body + 116) : 0;
  } else if (number < kMainModel) {
    model = LoadWord(base, wrestler + (number + 7745) * 4);
  }
  if (model == 0 || static_cast<int32_t>(bone) < 0) {
    return false;
  }
  PPCContext ctx = caller;
  ctx.r3.u64 = model;
  ctx.r4.u64 = bone;
  REX_CALL_INDIRECT_FUNC(LoadWord(base, LoadWord(base, model) + 12));
  // With the zero after it, so that no longer name fits.
  return ctx.r3.u32 != 0 &&
         std::memcmp(base + ctx.r3.u32, kHead.data(), kHead.size() + 1) == 0;
}
}  // namespace

// Sets the values of strand r4 for the wrestler's speed (f1), every frame. So a change of the setting
// shows at once.
REX_EXTERN(__imp__sub_8248D038);
REX_HOOK_RAW(sub_8248D038) {
  const uint32_t wrestler = ctx.r3.u32;
  const uint32_t strand = wrestler + kStrands + ctx.r4.u32 * kStrandSize;
  __imp__sub_8248D038(ctx, base);
  const float softness = g_hair_softness.load(std::memory_order_relaxed);
  if (softness >= 1.0f || !OnHead(ctx, base, wrestler, strand)) {
    return;
  }
  const hair::Swing swing = hair::Soften({LoadFloat(base, strand + kDrag),
                                          LoadFloat(base, strand + kGravity),
                                          LoadFloat(base, strand + kPull)},
                                         softness);
  StoreWord(base, strand + kDrag, std::bit_cast<uint32_t>(swing.drag));
  StoreWord(base, strand + kGravity, std::bit_cast<uint32_t>(swing.gravity));
  StoreWord(base, strand + kPull, std::bit_cast<uint32_t>(swing.pull));
}

// Reads a wrestler's tables of strands.
REX_EXTERN(__imp__sub_82491E70);
REX_HOOK_RAW(sub_82491E70) {
  const uint32_t wrestler = ctx.r3.u32;
  __imp__sub_82491E70(ctx, base);
  const uint32_t count = std::min(LoadWord(base, wrestler + kStrandCount), 16u);
  uint32_t hair = 0;
  for (uint32_t i = 0; i < count; ++i) {
    hair += OnHead(ctx, base, wrestler, wrestler + kStrands + i * kStrandSize);
  }
  REXLOG_INFO("Hair: {} strands, {} on the head, softness {}", count, hair,
              g_hair_softness.load(std::memory_order_relaxed));
}

REX_EXTERN(sub_822878F0);
REX_EXTERN(sub_825660D0);
REX_EXTERN(sub_824D5A08);
REX_EXTERN(sub_824E8EF0);

namespace {
constexpr uint32_t kMatch = 0x8356ECF8;
constexpr uint32_t kBloodLevel = 1444;
constexpr uint32_t kBleeding = 1450;

// Whether blood is on and the wrestler may show it. In a First Blood match it ends the match, so
// there the game decides alone. 0 at +283 of the wrestler's data is a man: the game lets no woman
// bleed.
bool CanBleed(const uint8_t* base, uint32_t wrestler) {
  const uint32_t state = LoadWord(base, wrestler + 4016);
  const uint32_t data = LoadWord(base, wrestler + 3380);
  return base[kMatch + 15229] != 0 && base[kMatch + 40] == 0 &&
         base[kMatch + 434 + LoadWord(base, wrestler + 140)] == 0 && !(state >= 10 && state <= 13) &&
         (LoadWord(base, wrestler + 792) & 0xFFFF) / 100 != 255 && data != 0 &&
         base[data + 283] == 0;
}

// The blood level, 0 to 3, a head hurt this much gets for certain. 0 when the player left it to the
// game. The first level is a few small cuts that hardly show, so it starts with the second.
int CertainBlood(int left, int most) {
  const float rate = g_blood_rate.load(std::memory_order_relaxed);
  if (rate <= 1.0f || most <= 0) {
    return 0;
  }
  const bool often = rate >= 10.0f;
  if (left * 100 <= most * (often ? 30 : 0)) {
    return 3;
  }
  return left * 100 <= most * (often ? 64 : 30) ? 2 : 0;
}

// Raises the wrestler's blood to `level`. The steps are the game's own, from 82642064 on. Each level
// shows its own cuts, on the face and then the chest, besides those before.
void Bleed(PPCContext& ctx, uint8_t* base, uint32_t wrestler, int level) {
  int next = base[wrestler + kBloodLevel] + 1;
  if (base[wrestler + kBleeding] == 0) {
    base[wrestler + kBleeding] = 1;
    ctx.r3.u64 = wrestler;
    sub_825660D0(ctx, base);
  }
  for (; next <= level; ++next) {
    ctx.r3.u64 = wrestler;
    ctx.r4.u64 = 0;
    ctx.r5.u64 = static_cast<uint64_t>(next - 1);
    sub_824D5A08(ctx, base);
  }
  // Whoever dealt the hit can get stained by it.
  uint32_t attacker = LoadWord(base, wrestler + 852);
  if (attacker == 0) {
    attacker = LoadWord(base, wrestler + 2868);
  }
  ctx.r3.u64 = attacker ? attacker : wrestler;
  ctx.r4.u64 = wrestler;
  sub_824E8EF0(ctx, base);
}
}  // namespace

// Runs when a move that can draw blood hits the wrestler in r4; only a few hits of a match do. The
// match settings at 8356ECF8 hold the game's blood option at +15229, and at +434 a byte for each
// wrestler that must not bleed. In a First Blood match (+40) there is no chance: the wrestler bleeds
// once the head has no health left. Some game modes, with a number at +4 of their state, allow blood
// in First Blood matches alone.
//
// Unless the player left the chance to the game, a head that is hurt enough bleeds for certain, in
// those modes too. BleedWhenHurt does the same for all other hits.
REX_EXTERN(__imp__sub_82641ED8);
REX_HOOK_RAW(sub_82641ED8) {
  // Points at the game's state, 4 bytes before the settings.
  constexpr uint32_t kGame = 0x8356ECF4;
  const uint32_t event = ctx.r3.u32;
  const uint32_t wrestler = ctx.r4.u32;
  const int level = base[wrestler + kBloodLevel];
  const bool option = base[kMatch + 15229] != 0;
  const bool kept = base[kMatch + 434 + LoadWord(base, wrestler + 140)] != 0;
  const bool first_blood = base[kMatch + 40] != 0;
  const uint32_t game = LoadWord(base, kGame);
  const uint32_t mode = game ? LoadWord(base, game + 0x10000 + 23232 + 4) : 0;
  const uint32_t state = LoadWord(base, wrestler + 4016);
  const uint32_t health = LoadWord(base, wrestler + 3364);
  const uint32_t data = LoadWord(base, wrestler + 3380);
  const int left = health ? LoadHalf(base, health + 52) : -1;
  const int most = health ? LoadHalf(base, health + 60) : -1;
  const int sex = data ? base[data + 283] : -1;
  const float rate = g_blood_rate.load(std::memory_order_relaxed);

  __imp__sub_82641ED8(ctx, base);

  const int certain = CertainBlood(left, most);
  bool forced = false;
  if (base[wrestler + kBloodLevel] < certain && CanBleed(base, wrestler)) {
    forced = true;
    const uint64_t result = ctx.r3.u64;
    if (base[wrestler + kBleeding] == 0) {
      base[event + 48] = 56;
    }
    Bleed(ctx, base, wrestler, certain);
    ctx.r3.u64 = result;
  }
  // What draws the blood on the face, and the wrestler's model it draws on.
  const uint64_t result = ctx.r3.u64;
  ctx.r3.u64 = LoadWord(base, wrestler + 4032);
  sub_822878F0(ctx, base);
  const uint32_t face = ctx.r3.u32;
  ctx.r3.u64 = result;
  REXLOG_INFO(
      "Blood: rate {}, option {}, kept from bleeding {}, First Blood {}, mode {}, state {}, sex {}, "
      "head {}/{}, level {} to {}{}, face {:08X} on {:08X}",
      rate, option, kept, first_blood, mode, state, sex, left, most, level,
      base[wrestler + kBloodLevel], forced ? " (made certain)" : "", face,
      face ? LoadWord(base, face + 36) : 0);
}

namespace {
using StatusClock = std::chrono::steady_clock;
std::mutex g_status_mutex;
std::vector<WrestlerStatus> g_statuses;
StatusClock::time_point g_status_time;
}  // namespace

std::vector<WrestlerStatus> BodyStatus() {
  const std::lock_guard lock(g_status_mutex);
  if (!g_body_status.load(std::memory_order_relaxed) ||
      StatusClock::now() - g_status_time > std::chrono::seconds(1)) {
    return {};
  }
  return g_statuses;
}

bool MatchRunning() {
  const std::lock_guard lock(g_status_mutex);
  return StatusClock::now() - g_status_time <= std::chrono::seconds(1) && !g_statuses.empty();
}

REX_EXTERN(sub_822F1998);
REX_EXTERN(sub_82258E00);

// Reads the wrestlers' health ten times a second. 834F5D80 points to up to 9 people of the match, the
// wrestlers in the first 6. A wrestler has the health at +3364, whose halfwords from +52 are what is
// left in the head, the body, the arms and the legs, and those from +60 the most each can have, and
// at +3380 their own data, with their number at +252.
static void ReadBodyStatus(const PPCContext& caller, uint8_t* base) {
  constexpr uint32_t kPeople = 0x834F5D80;
  const auto now = StatusClock::now();
  {
    const std::lock_guard lock(g_status_mutex);
    if (now - g_status_time < std::chrono::milliseconds(100)) {
      return;
    }
    g_status_time = now;
  }
  PPCContext ctx = caller;
  std::vector<WrestlerStatus> statuses;
  for (uint32_t slot = 0; slot < 6; ++slot) {
    const uint32_t wrestler = LoadWord(base, kPeople + slot * 4);
    if (wrestler == 0 || LoadWord(base, wrestler + 240) == 0) {
      continue;
    }
    const uint32_t health = LoadWord(base, wrestler + 3364);
    const uint32_t data = LoadWord(base, wrestler + 3380);
    // The game's own choice of whom its match display covers.
    ctx.r3.u64 = wrestler;
    sub_822F1998(ctx, base);
    if (ctx.r3.u32 == 0 || health == 0 || data == 0) {
      continue;
    }
    WrestlerStatus status;
    for (uint32_t part = 0; part < 4; ++part) {
      const auto left = static_cast<float>(LoadHalf(base, health + 52 + part * 2));
      const auto most = static_cast<float>(LoadHalf(base, health + 60 + part * 2));
      status.health[part] = most > 0.0f ? std::clamp(left / most, 0.0f, 1.0f) : 1.0f;
    }
    // The name over the wrestler's head.
    ctx.r3.u64 = data + 252;
    ctx.r4.u64 = LoadWord(base, data + 1860);
    ctx.r5.u64 = 0;
    sub_82258E00(ctx, base);
    if (ctx.r3.u32 != 0) {
      const auto* name = reinterpret_cast<const char*>(base + ctx.r3.u32);
      status.name.assign(name, strnlen(name, 64));
    }
    statuses.push_back(std::move(status));
  }
  const std::lock_guard lock(g_status_mutex);
  if (statuses.size() != g_statuses.size()) {
    REXLOG_INFO("Body status: {} wrestlers", statuses.size());
  }
  g_statuses = std::move(statuses);
}

namespace {
struct Bleeder {
  uint32_t wrestler = 0;
  int level = 0;
  int health = 0;
  StatusClock::time_point next_hit;
  StatusClock::time_point next_drip;
};
// The game's main thread only.
Bleeder g_bleeders[6];
uint32_t g_blood_seed = 1;
std::atomic<bool> g_mat_bloody{false};
}  // namespace

// Has bleeding wrestlers leave blood on the ring's mat, which the game does not draw: when the
// bleeding starts or gets worse, when they get hurt, and now and then as they go. A wrestler stands
// at +176 and +184, in centimeters from the ring's middle.
static void SpillBlood(const uint8_t* base) {
  constexpr uint32_t kPeople = 0x834F5D80;
  constexpr float kRing = 310.0f;
  const auto spill = g_spill_blood.load(std::memory_order_relaxed);
  if (!spill) {
    return;
  }
  const auto now = StatusClock::now();
  for (uint32_t slot = 0; slot < 6; ++slot) {
    Bleeder& bleeder = g_bleeders[slot];
    const uint32_t wrestler = LoadWord(base, kPeople + slot * 4);
    const uint32_t health = wrestler ? LoadWord(base, wrestler + 3364) : 0;
    if (health == 0 || LoadWord(base, wrestler + 240) == 0) {
      bleeder = {};
      continue;
    }
    const int level = base[wrestler + 1444];
    int left = 0, most = 0;
    for (uint32_t part = 0; part < 4; ++part) {
      left += LoadHalf(base, health + 52 + part * 2);
      most += LoadHalf(base, health + 60 + part * 2);
    }
    const Bleeder before = std::exchange(
        bleeder, {wrestler, level, left, bleeder.next_hit, bleeder.next_drip});
    if (level == 0 || before.wrestler != wrestler) {
      continue;
    }
    uint32_t kind;
    if (level > before.level) {
      kind = 2;
    } else if (now >= before.next_hit && (before.health - left) * 100 > most) {
      kind = 1;
    } else if (now >= before.next_drip) {
      kind = 0;
    } else {
      // Small losses add up to a hit.
      bleeder.health = std::max(left, std::min(before.health, left + most / 50));
      continue;
    }
    bleeder.next_hit = now + std::chrono::milliseconds(500);
    bleeder.next_drip = now + std::chrono::milliseconds(2000 + g_blood_seed * 7919 % 3500);
    const float x = std::bit_cast<float>(LoadWord(base, wrestler + 176));
    const float z = std::bit_cast<float>(LoadWord(base, wrestler + 184));
    if (kind != 0) {
      REXLOG_INFO("Blood: {} by wrestler {} at {:.0f}, {:.0f}, {:.0f}, level {}",
                  kind == 2 ? "a burst" : "a hit", slot, x,
                  std::bit_cast<float>(LoadWord(base, wrestler + 180)), z, level);
    }
    if (std::abs(x) < kRing && std::abs(z) < kRing) {
      spill(x, z, kind, ++g_blood_seed);
      g_mat_bloody.store(true, std::memory_order_relaxed);
    }
  }
}

// Moves that can draw blood hit only a few times in a match. So, unless the player left the chance to
// the game, any hit to a head that is hurt enough does it too.
static void BleedWhenHurt(const PPCContext& caller, uint8_t* base) {
  constexpr uint32_t kPeople = 0x834F5D80;
  struct Head {
    uint32_t wrestler = 0;
    int left = 0;
  };
  static Head heads[6];  // The game's main thread only.
  for (uint32_t slot = 0; slot < 6; ++slot) {
    const uint32_t wrestler = LoadWord(base, kPeople + slot * 4);
    const uint32_t health = wrestler ? LoadWord(base, wrestler + 3364) : 0;
    if (health == 0 || LoadWord(base, wrestler + 240) == 0) {
      heads[slot] = {};
      continue;
    }
    const int left = LoadHalf(base, health + 52), most = LoadHalf(base, health + 60);
    const Head before = std::exchange(heads[slot], {wrestler, left});
    if (before.wrestler != wrestler || left >= before.left) {
      continue;
    }
    const int level = base[wrestler + kBloodLevel], certain = CertainBlood(left, most);
    if (level < certain && CanBleed(base, wrestler)) {
      PPCContext ctx = caller;
      Bleed(ctx, base, wrestler, certain);
      REXLOG_INFO("Blood: a hit to the head of wrestler {}, {}/{}, level {} to {}", slot, left, most,
                  level, base[wrestler + kBloodLevel]);
    }
  }
}

namespace {
// The kind of scene: 1 is a match, 5 one that plays by itself, such as an entrance or the winner's
// celebration.
constexpr uint32_t kSceneKind = 0x834F5DF0;
constexpr uint32_t kPlaysItself = 5;

// The blood of the last match, for when the game makes the wrestlers anew, clean, for the scene after
// it.
struct LastBlood {
  std::mutex mutex;  // The game may make wrestlers on a thread that loads.
  // The wrestler's number (+112) and the most blood shown.
  std::vector<std::pair<uint32_t, int>> levels;
  StatusClock::time_point seen;

  // Whether the match is so recent that a scene now belongs to it. With `mutex` held.
  bool Recent(std::chrono::seconds most) const {
    return !levels.empty() && StatusClock::now() - seen < most;
  }
};
LastBlood g_last_blood;

void RememberBlood(const uint8_t* base) {
  constexpr uint32_t kPeople = 0x834F5D80;
  if (LoadWord(base, kSceneKind) == kPlaysItself) {
    return;
  }
  const std::lock_guard lock(g_last_blood.mutex);
  for (uint32_t slot = 0; slot < 6; ++slot) {
    const uint32_t wrestler = LoadWord(base, kPeople + slot * 4);
    if (wrestler == 0 || LoadWord(base, wrestler + 240) == 0) {
      continue;
    }
    const int level = base[wrestler + kBloodLevel];
    if (level < 1 || level > 3) {
      continue;
    }
    const uint32_t number = LoadWord(base, wrestler + 112);
    const auto known = std::ranges::find(g_last_blood.levels, number,
                                         &std::pair<uint32_t, int>::first);
    if (known == g_last_blood.levels.end()) {
      g_last_blood.levels.emplace_back(number, level);
    } else {
      known->second = std::max(known->second, level);
    }
    g_last_blood.seen = StatusClock::now();
  }
}

// Shows the match's blood again in the scene after it. Once a second, because a wrestler's model can
// come later than the wrestler; what already shows stays as it is.
void KeepBloodAfterMatch(const PPCContext& caller, uint8_t* base) {
  constexpr uint32_t kPeople = 0x834F5D80;
  constexpr uint32_t kOption = kMatch + 15229;
  static uint32_t last_kind = UINT32_MAX;
  static StatusClock::time_point next;
  static uint32_t restored[6];
  const uint32_t kind = LoadWord(base, kSceneKind);
  if (kind != last_kind) {
    REXLOG_INFO("Scene kind: {}", kind);
    last_kind = kind;
    std::ranges::fill(restored, 0);
  }
  const auto now = StatusClock::now();
  if (kind != kPlaysItself || now < next) {
    return;
  }
  next = now + std::chrono::seconds(1);
  std::vector<std::pair<uint32_t, int>> levels;
  {
    const std::lock_guard lock(g_last_blood.mutex);
    if (!g_last_blood.Recent(std::chrono::seconds(60))) {
      return;
    }
    levels = g_last_blood.levels;
  }
  PPCContext ctx = caller;
  for (uint32_t slot = 0; slot < 6; ++slot) {
    const uint32_t wrestler = LoadWord(base, kPeople + slot * 4);
    if (wrestler == 0) {
      continue;
    }
    const auto known = std::ranges::find(levels, LoadWord(base, wrestler + 112),
                                         &std::pair<uint32_t, int>::first);
    if (known == levels.end()) {
      continue;
    }
    ctx.r3.u64 = LoadWord(base, wrestler + 4032);
    sub_822878F0(ctx, base);
    const uint32_t face = ctx.r3.u32;
    if (face == 0 || LoadWord(base, face + 36) == 0) {
      continue;
    }
    const int before = base[wrestler + kBloodLevel];
    // With the option off this would take the blood away, and the scene may have reset it.
    const uint8_t option = std::exchange(base[kOption], uint8_t{1});
    for (int level = 0; level < known->second; ++level) {
      ctx.r3.u64 = wrestler;
      ctx.r4.u64 = 0;
      ctx.r5.u64 = static_cast<uint64_t>(level);
      sub_824D5A08(ctx, base);
    }
    base[kOption] = option;
    if (restored[slot] != wrestler) {
      restored[slot] = wrestler;
      REXLOG_INFO("Blood: after the match, wrestler {} ({}), level {} to {}, option {}", slot,
                  known->first, before, known->second, option);
    }
  }
}
}  // namespace

// Makes a wrestler, without blood. So the mat is clean again too, except for the scene after a match.
REX_EXTERN(__imp__sub_824BC748);
REX_HOOK_RAW(sub_824BC748) {
  const uint32_t kind = LoadWord(base, kSceneKind);
  bool after_match = false;
  {
    const std::lock_guard lock(g_last_blood.mutex);
    after_match = kind == kPlaysItself && g_last_blood.Recent(std::chrono::seconds(60));
    if (!after_match) {
      g_last_blood.levels.clear();
    }
  }
  REXLOG_INFO("Wrestler made in scene kind {}{}", kind, after_match ? ", after the match" : "");
  const auto clean = g_clean_mat.load(std::memory_order_relaxed);
  if (!after_match && clean && g_mat_bloody.exchange(false, std::memory_order_relaxed)) {
    clean();
  }
  __imp__sub_824BC748(ctx, base);
}

// Fills in the settings of a new match, so the blood of the last one is over. The first seconds after
// a match don't count, in case the scene after it comes through here.
REX_EXTERN(__imp__sub_822630B0);
REX_HOOK_RAW(sub_822630B0) {
  {
    const std::lock_guard lock(g_last_blood.mutex);
    if (!g_last_blood.Recent(std::chrono::seconds(3))) {
      g_last_blood.levels.clear();
    }
  }
  __imp__sub_822630B0(ctx, base);
}

// Runs with every step of a match.
REX_EXTERN(__imp__sub_82456898);
REX_HOOK_RAW(sub_82456898) {
  __imp__sub_82456898(ctx, base);
  ReadBodyStatus(ctx, base);
  BleedWhenHurt(ctx, base);
  SpillBlood(base);
  RememberBlood(base);
}

// Draws the name and the meters of one wrestler.
REX_EXTERN(__imp__sub_822D0E70);
REX_HOOK_RAW(sub_822D0E70) {
  __imp__sub_822D0E70(ctx, base);
  ReadBodyStatus(ctx, base);
}

// Puts a save's table of wrestlers (r3) in place of the one from the game's files. The save's details
// of the wrestlers follow as a second block, which the callers that load a save copy right after. They
// pass the save as it lies in its file, behind a header of 32 bytes that starts with the sizes of both.
REX_EXTERN(__imp__sub_827326A8);
REX_HOOK_RAW(sub_827326A8) {
  constexpr uint32_t kTable = 0x83573D98;    // pointer to the table in use
  constexpr uint32_t kDetails = 0x83573DD4;  // the details in use
  constexpr uint32_t kTableBytes = 1270936;
  constexpr uint32_t kDetailsBytes = 762784;
  const uint32_t save = ctx.r3.u32;
  const uint32_t table = LoadWord(base, kTable);
  if (table != 0 && LoadWord(base, save - 32) == kTableBytes &&
      LoadWord(base, save - 28) == kDetailsBytes) {
    const uint32_t changed =
        roster::Keep(base + table, base + kDetails, base + save, base + save + kTableBytes + 4);
    REXLOG_INFO("Roster: a save was loaded, {} slots taken from the game's files", changed);
  }
  __imp__sub_827326A8(ctx, base);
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
