#include "memory_use.h"

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <mach/mach.h>

#include <algorithm>
#include <chrono>
#include <cstdint>
#include <format>
#include <map>
#include <string>
#include <vector>

#include <rex/logging/log_category.h>

#include "texture_mods.h"

namespace memory_use {
namespace {

constexpr auto kBetween = std::chrono::seconds(30);
constexpr size_t kMostKinds = 8;

std::string Kind(unsigned tag) {
  switch (tag) {
    case 0: return "untagged";
    case VM_MEMORY_MALLOC: return "malloc";
    case VM_MEMORY_MALLOC_SMALL: return "malloc small";
    case VM_MEMORY_MALLOC_LARGE: return "malloc large";
    case VM_MEMORY_MALLOC_TINY: return "malloc tiny";
    case VM_MEMORY_MALLOC_NANO: return "malloc nano";
    case VM_MEMORY_STACK: return "stacks";
    case VM_MEMORY_DYLIB: return "libraries";
    case VM_MEMORY_IOKIT: return "IOKit";
    case VM_MEMORY_COREGRAPHICS: return "CoreGraphics";
    default: return std::format("kind {}", tag);
  }
}

// The written pages of the address space, those the system has compressed included, by the kind of
// memory. Metal's own memory for the GPU only partly shows here.
std::string WrittenMemory() {
  std::map<unsigned, uint64_t> written;
  vm_address_t address = 0;
  natural_t depth = 0;
  unsigned regions = 0;
  for (;;) {
    vm_size_t size = 0;
    vm_region_submap_info_data_64_t info{};
    mach_msg_type_number_t count = VM_REGION_SUBMAP_INFO_COUNT_64;
    if (vm_region_recurse_64(mach_task_self(), &address, &size, &depth,
                             vm_region_recurse_info_t(&info), &count) != KERN_SUCCESS) {
      break;
    }
    if (info.is_submap) {
      ++depth;
      continue;
    }
    ++regions;
    written[info.user_tag] +=
        uint64_t(info.pages_dirtied + info.pages_swapped_out) * vm_kernel_page_size;
    address += size;
  }
  std::vector<std::pair<uint64_t, unsigned>> kinds;
  for (const auto& [tag, bytes] : written) {
    kinds.emplace_back(bytes, tag);
  }
  std::sort(kinds.rbegin(), kinds.rend());
  std::string text;
  for (size_t i = 0; i < kinds.size() && i < kMostKinds && kinds[i].first >> 20; ++i) {
    text += std::format("{}{} {}", i ? ", " : "", Kind(kinds[i].second), kinds[i].first >> 20);
  }
  return text + std::format(" ({} regions)", regions);
}

void Write() {
  static id<MTLDevice> const device = MTLCreateSystemDefaultDevice();
  task_vm_info_data_t info{};
  mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
  if (task_info(mach_task_self(), TASK_VM_INFO, task_info_t(&info), &count) != KERN_SUCCESS) {
    return;
  }
  const texture_mods::Loads mods = texture_mods::Counted();
  REXGPU_INFO("Memory: app {} MB; Metal {}, of it the game's textures {} in heaps of {}, mod "
              "pictures {}",
              info.phys_footprint >> 20, uint64_t(device.currentAllocatedSize) >> 20,
              textures_in_heaps.load(std::memory_order_relaxed) >> 20,
              texture_heaps.load(std::memory_order_relaxed) >> 20, mods.held >> 20);
  REXGPU_INFO("Memory: written MB: {}", WrittenMemory());
}

}  // namespace

void Report() {
  static std::chrono::steady_clock::time_point last;
  const auto now = std::chrono::steady_clock::now();
  if (now - last < kBetween) {
    return;
  }
  last = now;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    @autoreleasepool {
      Write();
    }
  });
}

}  // namespace memory_use
