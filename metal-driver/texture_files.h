// The game's textures as pictures: untiles and decodes what it holds in memory, and decodes DDS
// files, both to 8-bit RGBA. No Metal or XeniOS here, so tests/texture_files_test.cc can check it.

#pragma once

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <optional>
#include <vector>

namespace texture_files {

enum class Format {
  kBc1,  // DXT1
  kBc2,  // DXT2 and DXT3
  kBc3,  // DXT4 and DXT5
  kBc4,  // DXT5A: one channel
  kBc5,  // DXN: two channels, normal maps
  kR8,
  kBgra8,  // Direct3D 9's A8R8G8B8
  kRgba8,  // In DDS files only.
};

inline uint32_t BlockSize(Format format) {
  return format == Format::kR8 || format == Format::kBgra8 || format == Format::kRgba8 ? 1 : 4;
}

inline uint32_t BlockBytesLog2(Format format) {
  switch (format) {
    case Format::kR8: return 0;
    case Format::kBgra8:
    case Format::kRgba8: return 2;
    case Format::kBc1:
    case Format::kBc4: return 3;
    default: return 4;
  }
}

inline const char* Name(Format format) {
  switch (format) {
    case Format::kBc1: return "dxt1";
    case Format::kBc2: return "dxt3";
    case Format::kBc3: return "dxt5";
    case Format::kBc4: return "gray";
    case Format::kBc5: return "normal";
    case Format::kR8: return "gray8";
    default: return "rgba";
  }
}

struct Picture {
  uint32_t width = 0;
  uint32_t height = 0;
  std::vector<uint8_t> rgba;
};

// The largest mip level of a texture in the console's memory.
struct GuestLevel {
  const uint8_t* data = nullptr;
  size_t size = 0;
  uint32_t width = 0;
  uint32_t height = 0;
  Format format = Format::kRgba8;
  uint32_t rowPitch = 0;  // Bytes between rows of blocks.
  bool tiled = false;
  uint32_t endian = 0;  // 0 none, 1 bytes in 16 bits, 2 bytes in 32, 3 halves of 32.
};

// Where a block of a tiled 2D surface lies. `pitch` is in blocks, a multiple of 32.
inline size_t TiledOffset(uint32_t x, uint32_t y, uint32_t pitch, uint32_t log2Bytes) {
  const uint32_t macro = ((x >> 5) + (y >> 5) * (pitch >> 5)) << (log2Bytes + 7);
  const uint32_t micro = ((x & 7) + ((y & 0xE) << 2)) << log2Bytes;
  const uint32_t offset = macro + ((micro & ~0xFu) << 1) + (micro & 0xF) + ((y & 1) << 4);
  return ((offset & ~0x1FFu) << 3) + ((y & 16) << 7) + ((offset & 0x1C0) << 2) +
         (((((y & 8) >> 2) + (x >> 3)) & 3) << 6) + (offset & 0x3F);
}

namespace detail {

inline void Swap(uint8_t* data, size_t size, uint32_t endian) {
  if (endian == 1) {
    for (size_t i = 0; i + 1 < size; i += 2) std::swap(data[i], data[i + 1]);
  } else if (endian == 2) {
    for (size_t i = 0; i + 3 < size; i += 4) {
      std::swap(data[i], data[i + 3]);
      std::swap(data[i + 1], data[i + 2]);
    }
  } else if (endian == 3) {
    for (size_t i = 0; i + 3 < size; i += 4) {
      std::swap(data[i], data[i + 2]);
      std::swap(data[i + 1], data[i + 3]);
    }
  }
}

// `pixels` is 16 RGBA pixels. BC2 and BC3 always have four colors.
inline void DecodeColor(const uint8_t* block, bool opaque, uint8_t* pixels) {
  const uint32_t c[2] = {uint32_t(block[0] | block[1] << 8), uint32_t(block[2] | block[3] << 8)};
  uint8_t palette[4][4];
  for (int i = 0; i < 2; ++i) {
    const uint32_t r = c[i] >> 11, g = c[i] >> 5 & 63, b = c[i] & 31;
    palette[i][0] = uint8_t(r << 3 | r >> 2);
    palette[i][1] = uint8_t(g << 2 | g >> 4);
    palette[i][2] = uint8_t(b << 3 | b >> 2);
    palette[i][3] = 255;
  }
  const bool four = opaque || c[0] > c[1];
  for (int k = 0; k < 3; ++k) {
    const int a = palette[0][k], b = palette[1][k];
    palette[2][k] = uint8_t(four ? (2 * a + b + 1) / 3 : (a + b) / 2);
    palette[3][k] = uint8_t(four ? (a + 2 * b + 1) / 3 : 0);
  }
  palette[2][3] = 255;
  palette[3][3] = four ? 255 : 0;
  uint32_t bits;
  std::memcpy(&bits, block + 4, 4);
  for (int i = 0; i < 16; ++i, bits >>= 2) std::memcpy(pixels + i * 4, palette[bits & 3], 4);
}

// Writes one channel of 16 RGBA pixels.
inline void DecodeChannel(const uint8_t* block, uint8_t* channel) {
  const int a = block[0], b = block[1];
  uint8_t palette[8] = {uint8_t(a), uint8_t(b)};
  for (int i = 1; i < 7; ++i) {
    if (a > b) {
      palette[i + 1] = uint8_t(((7 - i) * a + i * b + 3) / 7);
    } else {
      palette[i + 1] = i < 5 ? uint8_t(((5 - i) * a + i * b + 2) / 5) : i == 5 ? 0 : 255;
    }
  }
  uint64_t bits = 0;
  std::memcpy(&bits, block + 2, 6);
  for (int i = 0; i < 16; ++i, bits >>= 3) channel[i * 4] = palette[bits & 7];
}

// `pixels` is 16 RGBA pixels, of which formats without 4x4 blocks fill the first.
inline void DecodeBlock(Format format, const uint8_t* block, uint8_t* pixels) {
  const auto gray = [&](int count) {
    for (int i = 0; i < count; ++i) {
      pixels[i * 4 + 1] = pixels[i * 4 + 2] = pixels[i * 4];
      pixels[i * 4 + 3] = 255;
    }
  };
  switch (format) {
    case Format::kBc1: DecodeColor(block, false, pixels); break;
    case Format::kBc2:
      DecodeColor(block + 8, true, pixels);
      for (int i = 0; i < 16; ++i) {
        pixels[i * 4 + 3] = uint8_t((block[i / 2] >> (i % 2 * 4) & 15) * 17);
      }
      break;
    case Format::kBc3:
      DecodeColor(block + 8, true, pixels);
      DecodeChannel(block, pixels + 3);
      break;
    case Format::kBc4:
      DecodeChannel(block, pixels);
      gray(16);
      break;
    case Format::kBc5:
      DecodeChannel(block, pixels);
      DecodeChannel(block + 8, pixels + 1);
      // The third axis is for whoever looks at the picture. The game works it out itself.
      for (int i = 0; i < 16; ++i) {
        const float x = pixels[i * 4] / 127.5f - 1, y = pixels[i * 4 + 1] / 127.5f - 1;
        pixels[i * 4 + 2] = uint8_t((std::sqrt(std::max(0.f, 1 - x * x - y * y)) + 1) * 127.5f);
        pixels[i * 4 + 3] = 255;
      }
      break;
    case Format::kR8:
      pixels[0] = block[0];
      gray(1);
      break;
    case Format::kBgra8:
      pixels[0] = block[2], pixels[1] = block[1], pixels[2] = block[0], pixels[3] = block[3];
      break;
    case Format::kRgba8: std::memcpy(pixels, block, 4); break;
  }
}

template <typename Offset>
std::optional<Picture> Decode(const GuestLevel& level, const Offset& offset) {
  const uint32_t block = BlockSize(level.format);
  const uint32_t bytes = 1u << BlockBytesLog2(level.format);
  Picture picture{level.width, level.height, {}};
  picture.rgba.resize(size_t(level.width) * level.height * 4);
  for (uint32_t y = 0; y < level.height; y += block) {
    for (uint32_t x = 0; x < level.width; x += block) {
      const size_t at = offset(x / block, y / block);
      if (at + bytes > level.size) return std::nullopt;
      uint8_t data[16];
      std::memcpy(data, level.data + at, bytes);
      uint8_t pixels[64];
      if (bytes > 1) Swap(data, bytes, level.endian);
      DecodeBlock(level.format, data, pixels);
      const uint32_t columns = std::min(block, level.width - x);
      for (uint32_t row = 0; row < block && y + row < level.height; ++row) {
        std::memcpy(&picture.rgba[(size_t(y + row) * level.width + x) * 4],
                    pixels + row * block * 4, columns * 4);
      }
    }
  }
  return picture;
}

}  // namespace detail

inline std::optional<Picture> DecodeGuest(const GuestLevel& level) {
  const uint32_t log2 = BlockBytesLog2(level.format);
  const uint32_t pitch = level.rowPitch >> log2;
  if (!level.width || !level.height || (level.tiled && (!pitch || pitch % 32))) return std::nullopt;
  return detail::Decode(level, [&](uint32_t x, uint32_t y) {
    return level.tiled ? TiledOffset(x, y, pitch, log2)
                       : size_t(y) * level.rowPitch + (size_t(x) << log2);
  });
}

// The largest mip level of a DDS file, but not of BC6 or BC7.
inline std::optional<Picture> DecodeDds(const uint8_t* file, size_t size) {
  const auto word = [&](size_t at) {
    uint32_t value;
    std::memcpy(&value, file + at, 4);
    return value;
  };
  const auto code = [](const char* text) {
    uint32_t value;
    std::memcpy(&value, text, 4);
    return value;
  };
  if (size < 128 || word(0) != code("DDS ")) return std::nullopt;
  GuestLevel level;
  level.height = word(12);
  level.width = word(16);
  size_t header = 128;
  const uint32_t four = word(84);
  if (word(80) & 4) {
    if (four == code("DXT1")) level.format = Format::kBc1;
    else if (four == code("DXT2") || four == code("DXT3")) level.format = Format::kBc2;
    else if (four == code("DXT4") || four == code("DXT5")) level.format = Format::kBc3;
    else if (four == code("ATI1") || four == code("BC4U")) level.format = Format::kBc4;
    else if (four == code("ATI2") || four == code("BC5U")) level.format = Format::kBc5;
    else if (four == code("DX10") && size >= 148) {
      header = 148;
      switch (word(128)) {  // DXGI_FORMAT, plain and sRGB.
        case 71: case 72: level.format = Format::kBc1; break;
        case 74: case 75: level.format = Format::kBc2; break;
        case 77: case 78: level.format = Format::kBc3; break;
        case 80: level.format = Format::kBc4; break;
        case 83: level.format = Format::kBc5; break;
        case 28: case 29: level.format = Format::kRgba8; break;
        case 87: case 91: level.format = Format::kBgra8; break;
        default: return std::nullopt;
      }
    } else {
      return std::nullopt;
    }
  } else if (word(88) == 32 && word(92) == 0x00FF0000) {
    level.format = Format::kBgra8;
  } else if (word(88) == 32 && word(92) == 0x000000FF) {
    level.format = Format::kRgba8;
  } else {
    return std::nullopt;
  }
  if (!level.width || !level.height || level.width > 4096 || level.height > 4096) {
    return std::nullopt;
  }
  const uint32_t block = BlockSize(level.format);
  const size_t row = size_t((level.width + block - 1) / block) << BlockBytesLog2(level.format);
  level.data = file + header;
  level.size = size - header;
  return detail::Decode(level, [&](uint32_t x, uint32_t y) {
    return y * row + (size_t(x) << BlockBytesLog2(level.format));
  });
}

// The next smaller mip level.
inline Picture Halve(const Picture& from) {
  Picture to{std::max(1u, from.width / 2), std::max(1u, from.height / 2), {}};
  to.rgba.resize(size_t(to.width) * to.height * 4);
  for (uint32_t y = 0; y < to.height; ++y) {
    const uint8_t* top = &from.rgba[size_t(std::min(y * 2, from.height - 1)) * from.width * 4];
    const uint8_t* bottom =
        &from.rgba[size_t(std::min(y * 2 + 1, from.height - 1)) * from.width * 4];
    uint8_t* out = &to.rgba[size_t(y) * to.width * 4];
    for (uint32_t x = 0; x < to.width; ++x) {
      const uint32_t left = std::min(x * 2, from.width - 1) * 4;
      const uint32_t right = std::min(x * 2 + 1, from.width - 1) * 4;
      for (uint32_t k = 0; k < 4; ++k) {
        *out++ = uint8_t((top[left + k] + top[right + k] + bottom[left + k] + bottom[right + k] + 2) / 4);
      }
    }
  }
  return to;
}

}  // namespace texture_files
