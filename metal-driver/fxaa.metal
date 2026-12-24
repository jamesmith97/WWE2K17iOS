// NVIDIA's FXAA 3.11, from XeniOS's third_party/fxaa, over the finished picture. It stands in for
// the presenter's own copy of the picture into the texture it shows (xe_copy_texture_convert_2d),
// and has the same textures and constants.

#include <metal_stdlib>
using namespace metal;

constexpr sampler kLinearClamp(coord::normalized, address::clamp_to_edge, filter::linear);

// The header has no Metal version. Its GLSL 1.30 one needs only these names.
#define vec2 float2
#define vec3 float3
#define vec4 float4
#define ivec2 int2
struct sampler2D {
  texture2d<float, access::sample> texture;
};

// FXAA finds edges by the brightness in alpha.
static float4 WithLuma(float4 color) {
  color.w = dot(float3(color.x, color.y, color.z), float3(0.299f, 0.587f, 0.114f));
  return color;
}
static float4 textureLod(sampler2D source, float2 position, float) {
  return WithLuma(source.texture.sample(kLinearClamp, position, level(0.0f)));
}
static float4 textureLodOffset(sampler2D source, float2 position, float, int2 offset) {
  return WithLuma(source.texture.sample(kLinearClamp, position, level(0.0f), offset));
}

#define FXAA_PC 1
#define FXAA_GLSL_130 1
#define FXAA_GATHER4_ALPHA 0
// The quality XeniOS uses for its FXAA on other systems.
#define FXAA_QUALITY__PRESET 12
#include "FXAA3_11.h"

struct Constants {
  uint width;
  uint height;
  uint slice;
  uint flags;
};
constant uint kSwapRedBlue = 1u;

kernel void fxaa(texture2d<float, access::sample> source [[texture(0)]],
                 texture2d<half, access::write> output [[texture(1)]],
                 constant Constants& constants [[buffer(0)]],
                 uint2 pixel [[thread_position_in_grid]]) {
  if (pixel.x >= constants.width || pixel.y >= constants.height) {
    return;
  }
  const float2 texel = 1.0f / float2(constants.width, constants.height);
  const float4 unused = float4(0.0f);
  const sampler2D picture = {source};
  const float4 color = FxaaPixelShader(
      (float2(pixel) + 0.5f) * texel, unused, picture, picture, picture, texel, unused, unused,
      unused, 0.75f, 0.166f, 0.0833f, 0.0f, 0.0f, 0.0f, unused);
  const bool swap = (constants.flags & kSwapRedBlue) != 0;
  output.write(half4(swap ? color.z : color.x, color.y, swap ? color.x : color.z, 1.0f), pixel);
}
