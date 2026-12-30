// How hurt each wrestler in the ring is, read from the running match by game_fixes.cpp.

#pragma once

#include <array>
#include <atomic>
#include <string>
#include <vector>

struct WrestlerStatus {
  std::string name;
  // The share of health left, 0 to 1, in the head, the body, the arms and the legs.
  std::array<float, 4> health;
  bool operator==(const WrestlerStatus&) const = default;
};

// Whether BodyStatus tells anything. The app's settings change it at any time.
extern std::atomic<bool> g_body_status;

// The wrestlers of the match being played, in the game's order. Empty in menus and while the match
// is paused.
std::vector<WrestlerStatus> BodyStatus();

// Whether a match is being played: not in menus, scenes and pauses.
bool MatchRunning();
