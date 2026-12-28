// A picture with all its mip levels in ASTC 4x4, a quarter of what it takes as 8-bit RGBA, packed in
// one run of bytes that is also the file the mods keep of it. No Metal or XeniOS here, so
// tests/packed_picture_test.cc can check it.

#pragma once

#include <cstddef>
#include <cstdint>
#include <optional>
#include <vector>

#include "texture_files.h"

namespace packed_picture {

struct Level {
  uint32_t width;
  uint32_t height;
  const uint8_t* data;
  size_t size;
  uint32_t rowBytes;  // Between rows of blocks.
};

// Empty if the picture could not be compressed.
std::vector<uint8_t> Pack(texture_files::Picture picture);

// The levels of a packed picture, largest first, which point into `bytes`. Nothing if these are not
// a whole packed picture.
std::optional<std::vector<Level>> Unpack(const uint8_t* bytes, size_t size);

// What Pack() makes of a picture of this size.
size_t PackedSize(uint32_t width, uint32_t height);

}  // namespace packed_picture
