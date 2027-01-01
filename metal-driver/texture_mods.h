// Pictures of the player's own in place of the game's textures, the game's textures as pictures, and
// blood on the ring's mat (mat_blood.h).
//
// The environment, read once:
//   REX_METAL_MODS  a folder whose pictures (PNG, JPG, TGA or DDS, in any subfolder) replace the
//                   textures their names begin with: 16 hexadecimal digits, the hash of the texture's
//                   largest level in the console's memory.
//   REX_METAL_DUMP  a folder that gets each texture the game loads, once, as a PNG file of that name.
//
// In memory the pictures are compressed (packed_picture.h), and so kept in the app's caches folder
// for the next time.
//
// Called by XeniOS's texture cache (texture-cache.patch) on the renderer's command thread. Pictures
// are read and written on other threads. Textures are known by the address of XeniOS's object.

#pragma once

#include <cstdint>

#include "texture_files.h"

namespace texture_mods {

// Whether the rest needs calls. Always, for the mat.
bool Active();

// After a texture's largest level was loaded from the console's memory. True if the texture's views
// change.
bool Loaded(const void* texture, uint64_t hash, const texture_files::GuestLevel& level);
// After it was loaded with something no picture stands for. True if its views change.
bool LoadedOther(const void* texture);
void Destroyed(const void* texture);

// At every draw's texture requests. True if a picture finished loading, which changes views.
bool Poll();

// Pictures read from files so far, the memory they took, how many wait to be read.
struct Loads {
  uint64_t pictures = 0;
  uint64_t bytes = 0;
  unsigned waiting = 0;
  uint64_t held = 0;  // Bytes of the pictures in memory now.
};
Loads Counted();

// The id<MTLTexture>, not retained, to use in place of a view of the texture, or null. `swizzle` is
// four MTLTextureSwizzle bytes. The view is a 2D array of one.
void* View(const void* texture, const uint8_t* swizzle);

}  // namespace texture_mods
