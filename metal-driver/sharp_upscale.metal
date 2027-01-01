// Enlarges the finished picture to the screen in the one pass that has to be drawn anyway: a bicubic
// filter a little sharper than Catmull-Rom, kept from ringing around strong edges. The player's
// choice of picture tone is applied there too.
#include <metal_stdlib>
using namespace metal;

// As XeniOS's presenter fills them in.
struct RectConstants {
  float2 offset;
  float2 size;
};
struct SourceConstants {
  int2 outputOffset;
  float2 outputSizeInverse;
};

vertex float4 sharp_upscale_vs(uint index [[vertex_id]],
                               constant RectConstants& rect [[buffer(0)]]) {
  return float4(rect.offset + float2(index & 1, index >> 1) * rect.size, 0.0f, 1.0f);
}

// How sharp, chosen when the pipeline is made (sharp_upscale.mm).
constant float kSharpness [[function_constant(0)]];  // Of the filter: 0.5 is Catmull-Rom.
constant float kDetail [[function_constant(1)]];     // Added difference from the texels around.
constant float kRoom [[function_constant(2)]];       // Allowed past them, as a share of their range.

constant bool kEnlarge [[function_constant(3)]];     // Or else the picture fits as it is.
constant bool kToned [[function_constant(4)]];

struct ToneConstants {
  float4 gain;    // Of red, green and blue, and the saturation.
  float4 curves;  // Brightness and contrast, 0 for none.
};

// Black and white stay as they are, whatever the brightness and the contrast.
static float3 toned(float3 color, constant ToneConstants& tone) {
  const float gray = dot(color, float3(0.2126f, 0.7152f, 0.0722f));
  color = saturate(mix(float3(gray), color, tone.gain.w) * tone.gain.rgb);
  color += tone.curves.x * color * (1.0f - color);
  color += tone.curves.y * color * (1.0f - color) * (2.0f * color - 1.0f);
  return color;
}

fragment half4 sharp_upscale_ps(float4 position [[position]],
                                constant SourceConstants& constants [[buffer(0)]],
                                constant ToneConstants& tone [[buffer(1), function_constant(kToned)]],
                                texture2d<float> source [[texture(0)]]) {
  constexpr sampler smooth(filter::linear, address::clamp_to_edge);
  constexpr sampler exact(filter::nearest, address::clamp_to_edge);
  const float2 size = float2(source.get_width(), source.get_height());
  const float2 texel = 1.0f / size;
  const float2 place =
      (position.xy - float2(constants.outputOffset)) * constants.outputSizeInverse;
  if (!kEnlarge) {
    const float3 color = source.sample(smooth, place).rgb;
    return half4(half3(kToned ? toned(color, tone) : color), 1.0h);
  }
  const float2 at = place * size - 0.5f;
  const float2 base = floor(at);
  const float2 f = at - base;

  // Weights of the texels at -1, 0, 1 and 2.
  const float a = -kSharpness;
  const float2 g = 1.0f - f;
  const float2 w0 = a * f * g * g;
  const float2 w3 = a * g * f * f;
  const float2 w1 = ((a + 2.0f) * f - (a + 3.0f)) * f * f + 1.0f;
  const float2 w2 = 1.0f - w0 - w1 - w3;
  // The middle two are read together, by the hardware's own filter. The corners matter little.
  const float2 w12 = w1 + w2;
  const float2 middle = (base + 0.5f + w2 / w12) * texel;
  const float2 before = (base - 0.5f) * texel;
  const float2 after = (base + 2.5f) * texel;

  const float3 center = source.sample(smooth, middle).rgb;
  const float3 up = source.sample(smooth, float2(middle.x, before.y)).rgb;
  const float3 down = source.sample(smooth, float2(middle.x, after.y)).rgb;
  const float3 left = source.sample(smooth, float2(before.x, middle.y)).rgb;
  const float3 right = source.sample(smooth, float2(after.x, middle.y)).rgb;
  float4 sum = float4(center, 1.0f) * (w12.x * w12.y);
  sum += float4(up, 1.0f) * (w12.x * w0.y);
  sum += float4(down, 1.0f) * (w12.x * w3.y);
  sum += float4(left, 1.0f) * (w0.x * w12.y);
  sum += float4(right, 1.0f) * (w3.x * w12.y);
  const float3 sharp =
      sum.rgb / sum.a + (center - (up + down + left + right) * 0.25f) * kDetail;

  // No brighter or darker than the four texels around, with some room so that detail stays crisp.
  const float2 corner = (base + 0.5f) * texel;
  const float3 p = source.sample(exact, corner).rgb;
  const float3 q = source.sample(exact, corner, int2(1, 0)).rgb;
  const float3 r = source.sample(exact, corner, int2(0, 1)).rgb;
  const float3 s = source.sample(exact, corner, int2(1, 1)).rgb;
  const float3 low = min(min(p, q), min(r, s));
  const float3 high = max(max(p, q), max(r, s));
  const float3 room = (high - low) * kRoom + 0.004f;
  const float3 color = saturate(clamp(sharp, low - room, high + room));
  return half4(half3(kToned ? toned(color, tone) : color), 1.0h);
}
