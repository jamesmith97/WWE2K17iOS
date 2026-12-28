// Checks the compressed pictures of the mods. ASTCENC is a checkout of astc-encoder:
//   c++ -std=c++20 -O2 -DASTCENC_NEON=0 -DASTCENC_SVE=0 -DASTCENC_SSE=20 -DASTCENC_AVX=0
//       -DASTCENC_POPCNT=0 -DASTCENC_F16C=0 -I.. -I$ASTCENC/Source packed_picture_test.cc
//       ../packed_picture.cc $(ls $ASTCENC/Source/astcenc_*.cpp) -o /tmp/t && /tmp/t
// On Apple silicon ASTCENC_NEON=1 and ASTCENC_SSE=0.
#include "packed_picture.h"

#include <cmath>
#include <cstdio>
#include <cstdlib>

#include "astcenc.h"

#define CHECK(x)                                          \
  do {                                                    \
    if (!(x)) {                                           \
      std::printf("line %d: %s\n", __LINE__, #x);         \
      std::exit(1);                                       \
    }                                                     \
  } while (0)

int main() {
  texture_files::Picture picture{200, 70, {}};
  for (uint32_t y = 0; y < 70; ++y) {
    for (uint32_t x = 0; x < 200; ++x) {
      picture.rgba.insert(picture.rgba.end(),
                          {uint8_t(x), uint8_t(y * 3), uint8_t(128 + 60 * std::sin(x * 0.1)),
                           uint8_t(x + y < 100 ? 50 : 200)});
    }
  }
  const auto packed = packed_picture::Pack(picture);
  CHECK(packed.size() == packed_picture::PackedSize(200, 70));
  const auto levels = packed_picture::Unpack(packed.data(), packed.size());
  CHECK(levels && levels->size() == 8);
  CHECK((*levels)[0].rowBytes == 50 * 16 && (*levels)[0].size == 50 * 18 * 16);
  CHECK((*levels)[1].width == 100 && (*levels)[1].height == 35);
  CHECK(levels->back().width == 1 && levels->back().height == 1 && levels->back().size == 16);
  CHECK(levels->back().data + 16 == packed.data() + packed.size());

  astcenc_config config{};
  astcenc_context* context = nullptr;
  CHECK(astcenc_config_init(ASTCENC_PRF_LDR, 4, 4, 1, ASTCENC_PRE_FASTEST,
                            ASTCENC_FLG_DECOMPRESS_ONLY, &config) == ASTCENC_SUCCESS);
  CHECK(astcenc_context_alloc(&config, 1, &context, nullptr) == ASTCENC_SUCCESS);
  std::vector<uint8_t> back(picture.rgba.size());
  void* slice = back.data();
  astcenc_image image{200, 70, 1, ASTCENC_TYPE_U8, &slice};
  const astcenc_swizzle swizzle{ASTCENC_SWZ_R, ASTCENC_SWZ_G, ASTCENC_SWZ_B, ASTCENC_SWZ_A};
  CHECK(astcenc_decompress_image(context, (*levels)[0].data, (*levels)[0].size, &image, &swizzle,
                                 0) == ASTCENC_SUCCESS);
  astcenc_context_free(context);
  double error = 0;
  for (size_t i = 0; i < back.size(); ++i) {
    error += std::pow(double(back[i]) - picture.rgba[i], 2);
  }
  CHECK(std::sqrt(error / double(back.size())) < 4);

  CHECK(!packed_picture::Unpack(packed.data(), packed.size() - 1));
  CHECK(!packed_picture::Unpack(packed.data(), 8));
  auto broken = packed;
  broken[0] = 'X';
  CHECK(!packed_picture::Unpack(broken.data(), broken.size()));
  CHECK(packed_picture::Pack({}).empty());
  std::puts("ok");
}
