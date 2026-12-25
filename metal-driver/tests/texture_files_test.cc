// Checks texture_files.h on any computer:
//   c++ -std=c++20 -DNDEBUG -I.. texture_files_test.cc -o /tmp/t && /tmp/t
// With -DXENIOS -I<XeniOS>/src it also compares the tiling with XeniOS's own.
#include "texture_files.h"

#include <cstdio>
#include <cstdlib>

#ifdef XENIOS
#include "xenia/gpu/texture_address.h"
#endif

using namespace texture_files;

#define CHECK(x) \
  if (!(x)) { std::printf("%d: %s\n", __LINE__, #x); std::exit(1); }

int main() {
#ifdef XENIOS
  for (uint32_t log2 = 0; log2 <= 4; ++log2)
    for (uint32_t pitch : {32u, 96u, 256u})
      for (uint32_t y = 0; y < 128; ++y)
        for (uint32_t x = 0; x < pitch; ++x)
          CHECK(TiledOffset(x, y, pitch, log2) ==
                size_t(xe::gpu::texture_address::Tiled2D(int(x), int(y), pitch, log2)));
#endif
  // A tiled, byte-swapped 64x64 A8R8G8B8 texture whose red is x and green is y.
  std::vector<uint8_t> memory(64 * 64 * 4);
  for (uint32_t y = 0; y < 64; ++y)
    for (uint32_t x = 0; x < 64; ++x) {
      const uint8_t argb[4] = {200, uint8_t(x), uint8_t(y), 7};
      std::memcpy(&memory[TiledOffset(x, y, 64, 2)], argb, 4);
    }
  GuestLevel level{memory.data(), memory.size(), 64, 64, Format::kBgra8, 256, true, 2};
  auto picture = DecodeGuest(level);
  CHECK(picture);
  for (uint32_t y = 0; y < 64; ++y)
    for (uint32_t x = 0; x < 64; ++x) {
      const uint8_t* p = &picture->rgba[(y * 64 + x) * 4];
      CHECK(p[0] == x && p[1] == y && p[2] == 7 && p[3] == 200);
    }
  level.size -= 1;
  CHECK(!DecodeGuest(level));

  // Red and blue, all four colors in the first row.
  const uint8_t bc1[8] = {0x00, 0xF8, 0x1F, 0x00, 0xE4, 0, 0, 0};
  uint8_t pixels[64];
  detail::DecodeBlock(Format::kBc1, bc1, pixels);
  const uint8_t expected[16] = {255, 0, 0, 255, 0, 0, 255, 255, 170, 0, 85, 255, 85, 0, 170, 255};
  CHECK(!std::memcmp(pixels, expected, 16));
  const uint8_t bc4[8] = {255, 0, 0b10001000, 0b11000110, 0b11111010, 0, 0, 0};  // 0 1 2 3 4 5 6 7
  detail::DecodeBlock(Format::kBc4, bc4, pixels);
  const uint8_t steps[8] = {255, 0, 219, 182, 146, 109, 73, 36};
  for (int i = 0; i < 8; ++i) CHECK(pixels[i * 4] == steps[i]);

  std::vector<uint8_t> dds(128 + 8);
  std::memcpy(dds.data(), "DDS ", 4);
  dds[12] = dds[16] = 4;
  dds[80] = 4;
  std::memcpy(&dds[84], "DXT1", 4);
  std::memcpy(&dds[128], bc1, 8);
  picture = DecodeDds(dds.data(), dds.size());
  CHECK(picture && picture->width == 4 && !std::memcmp(picture->rgba.data(), expected, 16));
  CHECK(!DecodeDds(dds.data(), dds.size() - 1));

  Picture small{2, 1, {0, 0, 0, 0, 100, 200, 50, 255}};
  small = Halve(small);
  CHECK(small.width == 1 && small.height == 1 && small.rgba[0] == 50 && small.rgba[1] == 100);
  std::puts("ok");
}
