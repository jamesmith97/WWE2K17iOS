#include "pass_timing.h"

#import <Metal/Metal.h>

#include <algorithm>
#include <map>
#include <string>
#include <vector>

#include <rex/logging/log_category.h>

namespace pass_timing {
namespace {

constexpr NSUInteger kPasses = 512;
constexpr NSUInteger kSamplesPerPass = 4;  // Vertex start and end, fragment start and end.

bool g_timing = false;
id<MTLCounterSampleBuffer> g_samples = nil;
std::vector<std::string> g_passes;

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

// Such as "1280x2048 4x rows 720 first 64 color 70 ls depth 252 ls": size, samples, the rows the pass
// loads and stores, those its first draw reaches, and each attachment's pixel format with whether it
// is loaded (l) and stored (s) or resolved (r).
std::string Describe(MTLRenderPassDescriptor* pass, unsigned rows) {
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
             std::to_string(pass.renderTargetHeight ?: texture.height) + " first " +
             std::to_string(rows);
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

void Report() {
  NSData* data = [g_samples resolveCounterRange:NSMakeRange(0, g_passes.size() * kSamplesPerPass)];
  if (data.length < g_passes.size() * kSamplesPerPass * sizeof(MTLCounterResultTimestamp)) {
    return;
  }
  const auto* times = static_cast<const MTLCounterResultTimestamp*>(data.bytes);
  struct Cost {
    uint64_t vertex = 0;
    uint64_t fragment = 0;
    int passes = 0;
  };
  std::map<std::string, Cost> costs;
  uint64_t first = UINT64_MAX;
  uint64_t last = 0;
  // Zero for a stage that did not run.
  const auto length = [&](uint64_t start, uint64_t end) -> uint64_t {
    if (start == 0 || start == MTLCounterErrorValue || end == MTLCounterErrorValue || end <= start) {
      return 0;
    }
    first = std::min(first, start);
    last = std::max(last, end);
    return end - start;
  };
  for (size_t i = 0; i < g_passes.size(); ++i) {
    const auto* time = times + i * kSamplesPerPass;
    Cost& cost = costs[g_passes[i]];
    cost.vertex += length(time[0].timestamp, time[1].timestamp);
    cost.fragment += length(time[2].timestamp, time[3].timestamp);
    ++cost.passes;
  }
  if (last <= first) {
    return;
  }
  std::vector<std::pair<std::string, Cost>> sorted(costs.begin(), costs.end());
  std::sort(sorted.begin(), sorted.end(), [](const auto& a, const auto& b) {
    return a.second.vertex + a.second.fragment > b.second.vertex + b.second.fragment;
  });
  // Vertex work may overlap another pass's fragment work, so the shares can add up to over 100%.
  const double percent = 100.0 / double(last - first);
  REXGPU_INFO("Metal: one frame's {} render passes, as shares of {} GPU ticks:", g_passes.size(),
              last - first);
  for (size_t i = 0; i < sorted.size() && i < 10; ++i) {
    const Cost& cost = sorted[i].second;
    REXGPU_INFO("Metal:   {:.1f}% fragment, {:.1f}% vertex, {} passes: {}",
                double(cost.fragment) * percent, double(cost.vertex) * percent, cost.passes,
                sorted[i].first);
  }
}

}  // namespace

void Attach(void* pass, unsigned rows) {
  if (!g_timing || g_passes.size() == kPasses) {
    return;
  }
  auto* descriptor = (MTLRenderPassDescriptor*)pass;
  if (!g_samples) {
    id<MTLTexture> texture = descriptor.colorAttachments[0].texture ?: descriptor.depthAttachment.texture;
    g_samples = texture ? CreateSamples(texture.device) : nil;
    if (!g_samples) {
      g_timing = false;
      return;
    }
  }
  const NSUInteger index = g_passes.size() * kSamplesPerPass;
  g_passes.push_back(Describe(descriptor, rows));
  MTLRenderPassSampleBufferAttachmentDescriptor* samples = descriptor.sampleBufferAttachments[0];
  samples.sampleBuffer = g_samples;
  samples.startOfVertexSampleIndex = index;
  samples.endOfVertexSampleIndex = index + 1;
  samples.startOfFragmentSampleIndex = index + 2;
  samples.endOfFragmentSampleIndex = index + 3;
}

void Detach(void* pass) {
  // The renderer uses its descriptors again.
  if (g_timing) {
    ((MTLRenderPassDescriptor*)pass).sampleBufferAttachments[0].sampleBuffer = nil;
  }
}

void OnFrame(bool report) {
  g_timing = false;
  if (!report) {
    return;
  }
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
  g_timing = true;
}

}  // namespace pass_timing
