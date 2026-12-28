#include "sharp_upscale.h"

#import <Metal/Metal.h>

#include <atomic>
#include <iterator>

#include "xenia/base/logging.h"

// The compiled sharp_upscale.metal, as bytes: sharp_upscale_metallib and sharp_upscale_metallib_len.
#include "sharp_upscale_metallib.h"

namespace {
std::atomic<bool> g_enabled{false};

// The function constants of sharp_upscale.metal, from soft to very sharp.
constexpr float kLevels[][3] = {
    {0.4f, 0.0f, 0.04f}, {0.65f, 0.0f, 0.12f}, {0.75f, 0.2f, 0.2f}, {0.85f, 0.45f, 0.35f}};
std::atomic<uint32_t> g_level{1};

id<MTLRenderPipelineState> CreatePipeline(id<MTLDevice> device, MTLPixelFormat format,
                                          uint32_t level) {
  NSError* error = nil;
  dispatch_data_t data = dispatch_data_create(sharp_upscale_metallib, sharp_upscale_metallib_len,
                                              nullptr, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
  id<MTLLibrary> library = [device newLibraryWithData:data error:&error];
  dispatch_release(data);
  MTLRenderPipelineDescriptor* descriptor = [MTLRenderPipelineDescriptor new];
  id<MTLFunction> vertex = [library newFunctionWithName:@"sharp_upscale_vs"];
  MTLFunctionConstantValues* constants = [MTLFunctionConstantValues new];
  [constants setConstantValues:kLevels[level] type:MTLDataTypeFloat withRange:NSMakeRange(0, 3)];
  id<MTLFunction> fragment = [library newFunctionWithName:@"sharp_upscale_ps"
                                           constantValues:constants
                                                    error:&error];
  [constants release];
  descriptor.vertexFunction = vertex;
  descriptor.fragmentFunction = fragment;
  descriptor.colorAttachments[0].pixelFormat = format;
  id<MTLRenderPipelineState> pipeline =
      vertex && fragment ? [device newRenderPipelineStateWithDescriptor:descriptor error:&error]
                         : nil;
  [vertex release];
  [fragment release];
  [descriptor release];
  [library release];
  if (pipeline) {
    XELOGI("Sharp upscaling is ready, level {}", level);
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

id SharpUpscalePipeline(id device, uint32_t pixelFormat, size_t pictureWidth, size_t outputWidth) {
  if (outputWidth <= pictureWidth || !g_enabled.load(std::memory_order_relaxed)) {
    return nil;
  }
  static uint32_t format = 0;
  static uint32_t level = 0;
  static id<MTLRenderPipelineState> pipeline = nil;
  const uint32_t wanted = g_level.load(std::memory_order_relaxed);
  if (format != pixelFormat || level != wanted) {
    [pipeline release];
    pipeline = CreatePipeline(device, MTLPixelFormat(pixelFormat), wanted);
    format = pixelFormat;
    level = wanted;
  }
  return pipeline;
}
