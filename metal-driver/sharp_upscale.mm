#include "sharp_upscale.h"

#import <Metal/Metal.h>

#include <algorithm>
#include <atomic>
#include <iterator>
#include <mutex>

#include "xenia/base/logging.h"

// The compiled sharp_upscale.metal, as bytes: sharp_upscale_metallib and sharp_upscale_metallib_len.
#include "sharp_upscale_metallib.h"

namespace {
std::atomic<bool> g_enabled{false};

// The function constants of sharp_upscale.metal, from soft to very sharp.
constexpr float kLevels[][3] = {
    {0.4f, 0.0f, 0.04f}, {0.65f, 0.0f, 0.12f}, {0.75f, 0.2f, 0.2f}, {0.85f, 0.45f, 0.35f}};
std::atomic<uint32_t> g_level{1};

// ToneConstants of sharp_upscale.metal.
struct Tone {
  float gain[4] = {1.0f, 1.0f, 1.0f, 1.0f};
  float curves[4] = {};
};
std::mutex g_tone_mutex;
Tone g_tone;
std::atomic<bool> g_toned{false};

struct Kind {
  uint32_t format = 0;
  uint32_t level = 0;
  bool enlarge = false;
  bool toned = false;
  bool operator==(const Kind&) const = default;
};

id<MTLRenderPipelineState> CreatePipeline(id<MTLDevice> device, const Kind& kind) {
  NSError* error = nil;
  dispatch_data_t data = dispatch_data_create(sharp_upscale_metallib, sharp_upscale_metallib_len,
                                              nullptr, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
  id<MTLLibrary> library = [device newLibraryWithData:data error:&error];
  dispatch_release(data);
  MTLRenderPipelineDescriptor* descriptor = [MTLRenderPipelineDescriptor new];
  id<MTLFunction> vertex = [library newFunctionWithName:@"sharp_upscale_vs"];
  MTLFunctionConstantValues* constants = [MTLFunctionConstantValues new];
  [constants setConstantValues:kLevels[kind.level]
                          type:MTLDataTypeFloat
                     withRange:NSMakeRange(0, 3)];
  [constants setConstantValue:&kind.enlarge type:MTLDataTypeBool atIndex:3];
  [constants setConstantValue:&kind.toned type:MTLDataTypeBool atIndex:4];
  id<MTLFunction> fragment = [library newFunctionWithName:@"sharp_upscale_ps"
                                           constantValues:constants
                                                    error:&error];
  [constants release];
  descriptor.vertexFunction = vertex;
  descriptor.fragmentFunction = fragment;
  descriptor.colorAttachments[0].pixelFormat = MTLPixelFormat(kind.format);
  id<MTLRenderPipelineState> pipeline =
      vertex && fragment ? [device newRenderPipelineStateWithDescriptor:descriptor error:&error]
                         : nil;
  [vertex release];
  [fragment release];
  [descriptor release];
  [library release];
  if (pipeline) {
    XELOGI("Sharp upscaling is ready, level {}, tone {}", kind.level, kind.toned);
  } else {
    XELOGE("Sharp upscaling is unavailable: {}",
           error ? error.localizedDescription.UTF8String : "no function");
  }
  return pipeline;
}
}  // namespace

void SetSharpUpscale(bool enabled) { g_enabled.store(enabled, std::memory_order_relaxed); }

void SetSharpness(uint32_t level) {
  g_level.store(level < std::size(kLevels) ? level : 1, std::memory_order_relaxed);
}

void SetTone(float brightness, float contrast, float saturation, float warmth) {
  const auto part = [](float value) { return std::clamp(value, -1.0f, 1.0f); };
  Tone tone;
  tone.gain[0] = 1.0f + part(warmth) * 0.15f;
  tone.gain[2] = 1.0f - part(warmth) * 0.15f;
  tone.gain[3] = 1.0f + part(saturation) * (saturation > 0.0f ? 0.8f : 1.0f);
  tone.curves[0] = part(brightness) * 0.7f;
  tone.curves[1] = part(contrast) * 0.9f;
  {
    std::lock_guard lock(g_tone_mutex);
    g_tone = tone;
  }
  g_toned.store(brightness || contrast || saturation || warmth, std::memory_order_relaxed);
}

void SetPictureTone(id encoder) {
  Tone tone;
  {
    std::lock_guard lock(g_tone_mutex);
    tone = g_tone;
  }
  [(id<MTLRenderCommandEncoder>)encoder setFragmentBytes:&tone length:sizeof(tone) atIndex:1];
}

id SharpUpscalePipeline(id device, uint32_t pixelFormat, size_t pictureWidth, size_t outputWidth) {
  Kind wanted;
  wanted.format = pixelFormat;
  wanted.level = g_level.load(std::memory_order_relaxed);
  wanted.enlarge = outputWidth > pictureWidth && g_enabled.load(std::memory_order_relaxed);
  wanted.toned = g_toned.load(std::memory_order_relaxed);
  if (!wanted.enlarge && !wanted.toned) {
    return nil;
  }
  static Kind made;
  static id<MTLRenderPipelineState> pipeline = nil;
  if (!(made == wanted)) {
    [pipeline release];
    pipeline = CreatePipeline(device, wanted);
    made = wanted;
  }
  return pipeline;
}
