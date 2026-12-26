#include "sharp_upscale.h"

#import <Metal/Metal.h>

#include <atomic>

#include "xenia/base/logging.h"

// The compiled sharp_upscale.metal, as bytes: sharp_upscale_metallib and sharp_upscale_metallib_len.
#include "sharp_upscale_metallib.h"

namespace {
std::atomic<bool> g_enabled{false};

id<MTLRenderPipelineState> CreatePipeline(id<MTLDevice> device, MTLPixelFormat format) {
  NSError* error = nil;
  dispatch_data_t data = dispatch_data_create(sharp_upscale_metallib, sharp_upscale_metallib_len,
                                              nullptr, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
  id<MTLLibrary> library = [device newLibraryWithData:data error:&error];
  dispatch_release(data);
  MTLRenderPipelineDescriptor* descriptor = [MTLRenderPipelineDescriptor new];
  id<MTLFunction> vertex = [library newFunctionWithName:@"sharp_upscale_vs"];
  id<MTLFunction> fragment = [library newFunctionWithName:@"sharp_upscale_ps"];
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
    XELOGI("Sharp upscaling is ready");
  } else {
    XELOGE("Sharp upscaling is unavailable: {}",
           error ? error.localizedDescription.UTF8String : "no function");
  }
  return pipeline;
}
}  // namespace

void SetSharpUpscale(bool enabled) { g_enabled.store(enabled, std::memory_order_relaxed); }

id SharpUpscalePipeline(id device, uint32_t pixelFormat, size_t pictureWidth, size_t outputWidth) {
  if (outputWidth <= pictureWidth || !g_enabled.load(std::memory_order_relaxed)) {
    return nil;
  }
  static uint32_t format = 0;
  static id<MTLRenderPipelineState> pipeline = nil;
  if (format != pixelFormat) {
    [pipeline release];
    pipeline = CreatePipeline(device, MTLPixelFormat(pixelFormat));
    format = pixelFormat;
  }
  return pipeline;
}
