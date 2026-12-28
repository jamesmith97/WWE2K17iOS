#include "packed_picture.h"

#include <algorithm>
#include <cstring>
#include <memory>
#include <utility>

#include "astcenc.h"

namespace packed_picture {
namespace {

constexpr uint32_t kBlock = 4;
constexpr uint32_t kBlockBytes = 16;
constexpr uint32_t kLargest = 16384;

struct Header {
  char magic[4];
  uint32_t width;
  uint32_t height;
  uint32_t reserved;  // Keeps the blocks aligned to their size.
};
constexpr char kMagic[4] = {'W', 'P', 'K', '1'};

uint32_t Blocks(uint32_t texels) { return (texels + kBlock - 1) / kBlock; }

size_t LevelSize(uint32_t width, uint32_t height) {
  return size_t(Blocks(width)) * Blocks(height) * kBlockBytes;
}

}  // namespace

size_t PackedSize(uint32_t width, uint32_t height) {
  size_t size = sizeof(Header) + LevelSize(width, height);
  while (width > 1 || height > 1) {
    width = std::max(width / 2, 1u);
    height = std::max(height / 2, 1u);
    size += LevelSize(width, height);
  }
  return size;
}

std::vector<uint8_t> Pack(texture_files::Picture picture) {
  if (!picture.width || !picture.height || picture.width > kLargest || picture.height > kLargest) {
    return {};
  }
  astcenc_config config{};
  astcenc_context* made = nullptr;
  if (astcenc_config_init(ASTCENC_PRF_LDR, kBlock, kBlock, 1, ASTCENC_PRE_FASTEST, 0, &config) !=
          ASTCENC_SUCCESS ||
      astcenc_context_alloc(&config, 1, &made, nullptr) != ASTCENC_SUCCESS) {
    return {};
  }
  const std::unique_ptr<astcenc_context, decltype(&astcenc_context_free)> context(
      made, astcenc_context_free);

  std::vector<uint8_t> packed(PackedSize(picture.width, picture.height));
  Header header{{}, picture.width, picture.height, 0};
  std::memcpy(header.magic, kMagic, sizeof(kMagic));
  std::memcpy(packed.data(), &header, sizeof(header));
  size_t at = sizeof(header);
  for (;;) {
    void* slice = picture.rgba.data();
    astcenc_image image{picture.width, picture.height, 1, ASTCENC_TYPE_U8, &slice};
    const astcenc_swizzle swizzle{ASTCENC_SWZ_R, ASTCENC_SWZ_G, ASTCENC_SWZ_B, ASTCENC_SWZ_A};
    const size_t size = LevelSize(picture.width, picture.height);
    if (astcenc_compress_image(context.get(), &image, &swizzle, packed.data() + at, size, 0) !=
            ASTCENC_SUCCESS ||
        astcenc_compress_reset(context.get()) != ASTCENC_SUCCESS) {
      return {};
    }
    at += size;
    if (picture.width == 1 && picture.height == 1) {
      return packed;
    }
    picture = texture_files::Halve(picture);
  }
}

std::optional<std::vector<Level>> Unpack(const uint8_t* bytes, size_t size) {
  Header header;
  if (!bytes || size < sizeof(header)) {
    return std::nullopt;
  }
  std::memcpy(&header, bytes, sizeof(header));
  if (std::memcmp(header.magic, kMagic, sizeof(kMagic)) != 0 || !header.width || !header.height ||
      header.width > kLargest || header.height > kLargest ||
      size != PackedSize(header.width, header.height)) {
    return std::nullopt;
  }
  std::vector<Level> levels;
  uint32_t width = header.width, height = header.height;
  size_t at = sizeof(header);
  for (;;) {
    const size_t level = LevelSize(width, height);
    levels.push_back({width, height, bytes + at, level, Blocks(width) * kBlockBytes});
    at += level;
    if (width == 1 && height == 1) {
      return levels;
    }
    width = std::max(width / 2, 1u);
    height = std::max(height / 2, 1u);
  }
}

}  // namespace packed_picture
