#include "pass_timing.h"

#import <Metal/Metal.h>

#include <cxxabi.h>
#include <dlfcn.h>
#include <objc/runtime.h>

#include <algorithm>
#include <atomic>
#include <cstdlib>
#include <map>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

#include <rex/logging/log_category.h>

namespace pass_timing {
namespace {

constexpr NSUInteger kPasses = 512;
constexpr NSUInteger kSamplesPerPass = 4;  // Start and end, for render passes of both stages.
constexpr size_t kLines = 14;

struct Pass {
  std::string what;
  const void* caller;
  bool render;
};

std::atomic<bool> g_timing{false};
std::mutex g_mutex;  // Around what follows: the presenter has a thread of its own.
id<MTLCounterSampleBuffer> g_samples = nil;
std::vector<Pass> g_passes;

// A command buffer's own methods, which these stand in front of, may call each other.
thread_local bool g_inside = false;
IMP g_render = nullptr;
IMP g_compute = nullptr;
IMP g_compute_type = nullptr;
IMP g_compute_descriptor = nullptr;
IMP g_blit = nullptr;
IMP g_blit_descriptor = nullptr;

id<MTLCounterSampleBuffer> CreateSamples(id<MTLDevice> device) {
  if (![device supportsCounterSampling:MTLCounterSamplingPointAtStageBoundary]) {
    return nil;
  }
  for (id<MTLCounterSet> set in device.counterSets) {
    if ([set.name isEqualToString:MTLCommonCounterSetTimestamp]) {
      MTLCounterSampleBufferDescriptor* descriptor = [MTLCounterSampleBufferDescriptor new];
      descriptor.counterSet = set;
      descriptor.storageMode = MTLStorageModeShared;
      descriptor.sampleCount = kPasses * kSamplesPerPass;
      id<MTLCounterSampleBuffer> samples = [device newCounterSampleBufferWithDescriptor:descriptor
                                                                                  error:nil];
      [descriptor release];
      return samples;
    }
  }
  return nil;
}

// Such as "1280x2048 4x rows 720 color 70 ls depth 252 ls": size, samples, the rows the pass loads
// and stores, and each attachment's pixel format with whether it is loaded (l) and stored (s) or
// resolved (r).
std::string Describe(MTLRenderPassDescriptor* pass) {
  std::string size;
  std::string text;
  const auto add = [&](const char* kind, MTLRenderPassAttachmentDescriptor* attachment) {
    id<MTLTexture> texture = attachment.texture;
    if (!texture) {
      return;
    }
    if (size.empty()) {
      size = std::to_string(texture.width) + "x" + std::to_string(texture.height) + " " +
             std::to_string(texture.sampleCount) + "x rows " +
             std::to_string(pass.renderTargetHeight ?: texture.height);
    }
    text += std::string(" ") + kind + " " + std::to_string(NSUInteger(texture.pixelFormat)) + " ";
    text += attachment.loadAction == MTLLoadActionLoad ? "l" : "-";
    text += attachment.storeAction == MTLStoreActionDontCare ? "-" : "s";
    if (attachment.resolveTexture) {
      text += "r";
    }
  };
  for (NSUInteger i = 0; i < 4; ++i) {
    add("color", pass.colorAttachments[i]);
  }
  add("depth", pass.depthAttachment);
  return size + text;
}

// The function that started a pass, without its namespaces and parameters.
std::string NameOf(const void* caller) {
  Dl_info info;
  if (!dladdr(caller, &info)) {
    return "?";
  }
  if (!info.dli_sname) {
    return "+" + std::to_string(uintptr_t(caller) - uintptr_t(info.dli_fbase));
  }
  int status = 0;
  char* demangled = abi::__cxa_demangle(info.dli_sname, nullptr, nullptr, &status);
  std::string name = demangled ? demangled : info.dli_sname;
  std::free(demangled);
  if (name.empty() || name[0] == '-' || name[0] == '+') {
    return name;  // Objective-C.
  }
  name = name.substr(0, name.find('('));
  if (const size_t colons = name.rfind("::"); colons != std::string::npos) {
    name = name.substr(colons + 2);
  }
  return name;
}

// The index of a new pass's first sample, or NSNotFound.
NSUInteger Add(id<MTLCommandBuffer> buffer, std::string what, const void* caller, bool render) {
  if (!g_samples) {
    g_samples = CreateSamples(buffer.device);
  }
  if (!g_samples || g_passes.size() == kPasses) {
    return NSNotFound;
  }
  g_passes.push_back({std::move(what), caller, render});
  return (g_passes.size() - 1) * kSamplesPerPass;
}

struct Inside {
  Inside() { g_inside = true; }
  ~Inside() { g_inside = false; }
};

bool Timing() { return !g_inside && g_timing.load(std::memory_order_acquire); }

id StartRender(id self, SEL selector, MTLRenderPassDescriptor* pass) {
  using Method = id (*)(id, SEL, MTLRenderPassDescriptor*);
  const auto original = reinterpret_cast<Method>(g_render);
  // A pass that has samples of its own keeps them.
  if (!Timing() || !pass || pass.sampleBufferAttachments[0].sampleBuffer) {
    return original(self, selector, pass);
  }
  Inside inside;
  std::lock_guard lock(g_mutex);
  const NSUInteger index = Add(self, Describe(pass), __builtin_return_address(0), true);
  if (index == NSNotFound) {
    return original(self, selector, pass);
  }
  MTLRenderPassSampleBufferAttachmentDescriptor* samples = pass.sampleBufferAttachments[0];
  samples.sampleBuffer = g_samples;
  samples.startOfVertexSampleIndex = index;
  samples.endOfVertexSampleIndex = index + 1;
  samples.startOfFragmentSampleIndex = index + 2;
  samples.endOfFragmentSampleIndex = index + 3;
  id encoder = original(self, selector, pass);
  // The renderer uses its descriptors again.
  samples.sampleBuffer = nil;
  return encoder;
}

// With `pass`, one of the caller's. Otherwise nil if the pass is not timed.
id StartTimedCompute(id self, MTLComputePassDescriptor* pass, MTLDispatchType type,
                     const void* caller) {
  using Method = id (*)(id, SEL, MTLComputePassDescriptor*);
  Inside inside;
  std::lock_guard lock(g_mutex);
  const NSUInteger index = Add(self, "compute", caller, false);
  if (index == NSNotFound) {
    return nil;
  }
  if (!pass) {
    pass = [MTLComputePassDescriptor computePassDescriptor];
    pass.dispatchType = type;
  }
  MTLComputePassSampleBufferAttachmentDescriptor* samples = pass.sampleBufferAttachments[0];
  samples.sampleBuffer = g_samples;
  samples.startOfEncoderSampleIndex = index;
  samples.endOfEncoderSampleIndex = index + 1;
  id encoder = reinterpret_cast<Method>(g_compute_descriptor)(
      self, @selector(computeCommandEncoderWithDescriptor:), pass);
  samples.sampleBuffer = nil;
  return encoder;
}

id StartCompute(id self, SEL selector) {
  if (Timing()) {
    if (id encoder = StartTimedCompute(self, nil, MTLDispatchTypeSerial,
                                       __builtin_return_address(0))) {
      return encoder;
    }
  }
  return reinterpret_cast<id (*)(id, SEL)>(g_compute)(self, selector);
}

id StartComputeOfType(id self, SEL selector, MTLDispatchType type) {
  if (Timing()) {
    if (id encoder = StartTimedCompute(self, nil, type, __builtin_return_address(0))) {
      return encoder;
    }
  }
  return reinterpret_cast<id (*)(id, SEL, MTLDispatchType)>(g_compute_type)(self, selector, type);
}

id StartComputeWith(id self, SEL selector, MTLComputePassDescriptor* pass) {
  if (Timing() && pass && !pass.sampleBufferAttachments[0].sampleBuffer) {
    if (id encoder = StartTimedCompute(self, pass, pass.dispatchType,
                                       __builtin_return_address(0))) {
      return encoder;
    }
  }
  return reinterpret_cast<id (*)(id, SEL, MTLComputePassDescriptor*)>(g_compute_descriptor)(
      self, selector, pass);
}

id StartBlit(id self, SEL selector) {
  if (Timing()) {
    Inside inside;
    std::lock_guard lock(g_mutex);
    const NSUInteger index = Add(self, "blit", __builtin_return_address(0), false);
    if (index != NSNotFound) {
      MTLBlitPassDescriptor* pass = [MTLBlitPassDescriptor blitPassDescriptor];
      MTLBlitPassSampleBufferAttachmentDescriptor* samples = pass.sampleBufferAttachments[0];
      samples.sampleBuffer = g_samples;
      samples.startOfEncoderSampleIndex = index;
      samples.endOfEncoderSampleIndex = index + 1;
      return reinterpret_cast<id (*)(id, SEL, MTLBlitPassDescriptor*)>(g_blit_descriptor)(
          self, @selector(blitCommandEncoderWithDescriptor:), pass);
    }
  }
  return reinterpret_cast<id (*)(id, SEL)>(g_blit)(self, selector);
}

using Spans = std::vector<std::pair<uint64_t, uint64_t>>;

// How long at least one of the spans lasted.
uint64_t Covered(Spans spans) {
  std::sort(spans.begin(), spans.end());
  uint64_t covered = 0;
  uint64_t end = 0;
  for (const auto& [from, to] : spans) {
    if (to > end) {
      covered += to - std::max(from, end);
      end = to;
    }
  }
  return covered;
}

void Report() {
  NSData* data = [g_samples resolveCounterRange:NSMakeRange(0, g_passes.size() * kSamplesPerPass)];
  if (data.length < g_passes.size() * kSamplesPerPass * sizeof(MTLCounterResultTimestamp)) {
    return;
  }
  const auto* times = static_cast<const MTLCounterResultTimestamp*>(data.bytes);
  struct Cost {
    uint64_t first = 0;   // Vertex, or all of a compute or blit pass.
    uint64_t second = 0;  // Fragment.
    int passes = 0;
  };
  std::map<std::string, Cost> costs;
  Spans drawing, other, all;
  const auto length = [&](const MTLCounterResultTimestamp* time, bool render) -> uint64_t {
    const uint64_t start = time[0].timestamp;
    const uint64_t end = time[1].timestamp;
    // Zero for a stage that did not run.
    if (start == 0 || start == MTLCounterErrorValue || end == MTLCounterErrorValue || end <= start) {
      return 0;
    }
    (render ? drawing : other).emplace_back(start, end);
    all.emplace_back(start, end);
    return end - start;
  };
  for (size_t i = 0; i < g_passes.size(); ++i) {
    const Pass& pass = g_passes[i];
    const auto* time = times + i * kSamplesPerPass;
    Cost& cost = costs[NameOf(pass.caller) + " " + pass.what];
    cost.first += length(time, pass.render);
    if (pass.render) {
      cost.second += length(time + 2, true);
    }
    ++cost.passes;
  }
  if (all.empty()) {
    return;
  }
  uint64_t first = UINT64_MAX;
  uint64_t last = 0;
  for (const auto& [from, to] : all) {
    first = std::min(first, from);
    last = std::max(last, to);
  }
  std::vector<std::pair<std::string, Cost>> sorted(costs.begin(), costs.end());
  std::sort(sorted.begin(), sorted.end(), [](const auto& a, const auto& b) {
    return a.second.first + a.second.second > b.second.first + b.second.second;
  });
  // Timestamps are nanoseconds. Passes may overlap, so the parts can add up to more than the whole.
  const auto ms = [](uint64_t time) { return double(time) * 1e-6; };
  REXGPU_INFO("Metal: one frame's {} passes took {:.1f} ms: drawing {:.1f}, compute and copies {:.1f}, "
              "nothing {:.1f}",
              g_passes.size(), ms(last - first), ms(Covered(drawing)), ms(Covered(other)),
              ms(last - first - Covered(all)));
  for (size_t i = 0; i < sorted.size() && i < kLines; ++i) {
    const Cost& cost = sorted[i].second;
    REXGPU_INFO("Metal:   {:.2f} + {:.2f} ms, {} passes: {}", ms(cost.first), ms(cost.second),
                cost.passes, sorted[i].first);
  }
}

}  // namespace

void Watch(void* command_buffer) {
  static bool watching = false;
  if (watching || !command_buffer) {
    return;
  }
  watching = true;
  Class type = object_getClass((id)command_buffer);
  struct Hook {
    SEL selector;
    IMP replacement;
    IMP* original;
  };
  const Hook hooks[] = {
      {@selector(renderCommandEncoderWithDescriptor:), (IMP)StartRender, &g_render},
      {@selector(computeCommandEncoder), (IMP)StartCompute, &g_compute},
      {@selector(computeCommandEncoderWithDispatchType:), (IMP)StartComputeOfType, &g_compute_type},
      {@selector(computeCommandEncoderWithDescriptor:), (IMP)StartComputeWith,
       &g_compute_descriptor},
      {@selector(blitCommandEncoder), (IMP)StartBlit, &g_blit},
      {@selector(blitCommandEncoderWithDescriptor:), nullptr, &g_blit_descriptor},
  };
  for (const Hook& hook : hooks) {
    Method method = class_getInstanceMethod(type, hook.selector);
    if (!method) {
      return;
    }
    *hook.original = method_getImplementation(method);
  }
  for (const Hook& hook : hooks) {
    if (hook.replacement) {
      // Added to this class if a parent has it.
      class_replaceMethod(type, hook.selector, hook.replacement,
                          method_getTypeEncoding(class_getInstanceMethod(type, hook.selector)));
    }
  }
}

void OnFrame(bool report) {
  g_timing.store(false, std::memory_order_release);
  if (!report) {
    return;
  }
  std::lock_guard lock(g_mutex);
  @autoreleasepool {
    // The GPU finished that frame long ago.
    if (g_samples && !g_passes.empty()) {
      Report();
    }
  }
  g_passes.clear();
  // A buffer of its own for each timed frame, so that no old time is taken for a new one.
  [g_samples release];
  g_samples = nil;
  g_timing.store(true, std::memory_order_release);
}

}  // namespace pass_timing
