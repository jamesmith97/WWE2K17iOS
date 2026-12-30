// How freely the wrestlers' hair swings.

#pragma once

#include <algorithm>

namespace hair {

// What the game takes from the row of a strand in a wrestler's "SpringHairSetting" table, for the
// wrestler's speed. Each step takes `drag` of a joint's speed away and adds `gravity`, and `pull`
// moves the joint towards the straight line through the two before it, which is what looks stiff.
struct Swing {
  float drag;
  float gravity;
  float pull;
};

// 1 leaves the swing as the game has it, less is softer. Gravity and pull shrink together, because
// their ratio is what shapes the hair at rest: it keeps its style and only takes longer to follow
// the head and to settle. Strands that are soft already change less, or they would seem to float.
inline Swing Soften(Swing swing, float softness) {
  if (softness >= 1.0f) {
    return swing;
  }
  float share = softness;
  if (swing.gravity > 0.0f) {
    share = std::max(share, softness / 3.0f / swing.gravity);
  }
  if (swing.pull > 0.0f) {
    share = std::max(share, 0.02f / swing.pull);
  }
  share = std::min(share, 1.0f);
  // Without drag a soft strand would swing on and on.
  return {std::max(swing.drag, std::min(0.15f, swing.drag + 0.1f)), swing.gravity * share,
          swing.pull * share};
}

}  // namespace hair
