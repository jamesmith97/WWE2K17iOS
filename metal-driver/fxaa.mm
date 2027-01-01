#include "fxaa.h"

#import <Metal/Metal.h>

#include <atomic>

#include "xenia/base/logging.h"

// The compiled fxaa.metal, as bytes: fxaa_metallib and fxaa_metallib_len.
#include "fxaa_metallib.h"

namespace {
std::atomic<bool> g_enabled{false};

id<MTLComputePipelineState> CreatePipeline(id<MTLDevice> device) {
  NSError* error = nil;
  dispatch_data_t data = dispatch_data_create(fxaa_metallib, fxaa_metallib_len, nullptr,
                                              DISPATCH_DATA_DESTRUCTOR_DEFAULT);
  id<MTLLibrary> library = [device newLibraryWithData:data error:&error];
  dispatch_release(data);
  id<MTLFunction> function = [library newFunctionWithName:@"fxaa"];
  id<MTLComputePipelineState> pipeline =
      function ? [device newComputePipelineStateWithFunction:function error:&error] : nil;
  [function release];
  [library release];
  if (pipeline) {
    XELOGI("FXAA is ready");
  } else {
    XELOGE("FXAA is unavailable: {}", error ? error.localizedDescription.UTF8String : "no function");
  }
  return pipeline;
}
}  // namespace

void SetFxaa(bool enabled) { g_enabled.store(enabled, std::memory_order_relaxed); }

id FxaaPipeline(id device) {
  if (!g_enabled.load(std::memory_order_relaxed)) {
    return nil;
  }
  static id<MTLComputePipelineState> pipeline = CreatePipeline(device);
  return pipeline;
}
