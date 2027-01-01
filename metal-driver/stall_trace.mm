#include "stall_trace.h"

#include <dlfcn.h>
#include <mach/mach.h>
#include <pthread.h>

#include <array>
#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstring>
#include <format>
#include <string>
#include <thread>
#include <vector>

#include <rex/logging/log_category.h>

#include "host_pause.h"

namespace stall_trace {
namespace {

using Clock = std::chrono::steady_clock;
using std::chrono::milliseconds;

// The threads are read twice in a stall, to tell one that waits from one that works.
constexpr std::array kReadAfter{milliseconds(90), milliseconds(200)};
constexpr auto kBetweenStalls = std::chrono::seconds(4);
constexpr int kMostStalls = 40;  // Loading screens have many too.
constexpr size_t kFrames = 9;
// Without the bits of a signed return address.
constexpr uint64_t kAddressBits = (uint64_t(1) << 39) - 1;

std::atomic<Clock::rep> g_last_frame{0};

struct Stack {
  char name[64] = {};
  int priority = 0;
  bool running = false;  // On a core, or ready for one.
  std::array<uint64_t, kFrames> code{};
  size_t count = 0;
};

// Reads another thread's registers and return addresses. Between suspend and resume it may take no
// lock, so nothing there allocates: the thread could hold the allocator's.
bool Read(thread_act_t thread, Stack& stack) {
  thread_extended_info_data_t extended{};
  mach_msg_type_number_t size = THREAD_EXTENDED_INFO_COUNT;
  if (thread_info(thread, THREAD_EXTENDED_INFO, thread_info_t(&extended), &size) == KERN_SUCCESS) {
    strlcpy(stack.name, extended.pth_name, sizeof(stack.name));
    stack.priority = extended.pth_curpri;
    stack.running = extended.pth_run_state == TH_STATE_RUNNING;
  }
  if (thread_suspend(thread) != KERN_SUCCESS) {
    return false;
  }
  arm_thread_state64_t state{};
  size = ARM_THREAD_STATE64_COUNT;
  if (thread_get_state(thread, ARM_THREAD_STATE64, thread_state_t(&state), &size) == KERN_SUCCESS) {
    stack.code[stack.count++] = uint64_t(__darwin_arm_thread_state64_get_pc(state)) & kAddressBits;
    stack.code[stack.count++] = uint64_t(__darwin_arm_thread_state64_get_lr(state)) & kAddressBits;
    uint64_t frame = uint64_t(__darwin_arm_thread_state64_get_fp(state)) & kAddressBits;
    while (stack.count < kFrames && frame && frame % 8 == 0) {
      uint64_t record[2] = {};  // The caller's frame and the return address.
      vm_size_t read = 0;
      if (vm_read_overwrite(mach_task_self(), frame, sizeof(record), vm_address_t(record), &read) !=
              KERN_SUCCESS ||
          read != sizeof(record) || !record[1]) {
        break;
      }
      stack.code[stack.count++] = record[1] & kAddressBits;
      const uint64_t next = record[0] & kAddressBits;
      if (next <= frame) {
        break;
      }
      frame = next;
    }
  }
  thread_resume(thread);
  return stack.count != 0;
}

std::string Name(uint64_t code) {
  Dl_info info{};
  if (!dladdr(reinterpret_cast<const void*>(code), &info)) {
    return std::format("{:x}", code);
  }
  if (info.dli_sname) {
    return std::string(info.dli_sname).substr(0, 60);
  }
  const std::string file = info.dli_fname ? info.dli_fname : "";
  return std::format("{}+{:x}", file.substr(file.rfind('/') + 1),
                     code - reinterpret_cast<uint64_t>(info.dli_fbase));
}

void WriteThreads(milliseconds still) {
  thread_act_array_t threads = nullptr;
  mach_msg_type_number_t count = 0;
  if (task_threads(mach_task_self(), &threads, &count) != KERN_SUCCESS) {
    return;
  }
  const thread_act_t self = pthread_mach_thread_np(pthread_self());
  std::vector<Stack> stacks(count);
  for (mach_msg_type_number_t i = 0; i < count; ++i) {
    if (threads[i] != self) {
      Read(threads[i], stacks[i]);
    }
    mach_port_deallocate(mach_task_self(), threads[i]);
  }
  vm_deallocate(mach_task_self(), vm_address_t(threads), count * sizeof(thread_act_t));
  REXGPU_INFO("Stall: no new frame for {} ms", still.count());
  for (const Stack& stack : stacks) {
    if (!stack.count) {
      continue;
    }
    std::string text = Name(stack.code[0]);
    if (text == "__workq_kernreturn") {
      continue;  // A spare thread of the system's.
    }
    std::string last = text;
    for (size_t i = 1; i < stack.count; ++i) {
      std::string name = Name(stack.code[i]);
      if (name != last) {
        text += " < " + name;
      }
      last = std::move(name);
    }
    REXGPU_INFO("Stall: {} {}{}: {}", stack.name[0] ? stack.name : "unnamed", stack.priority,
                stack.running ? " running" : "", text);
  }
}

void Watch() {
  pthread_setname_np("Stall Watch");
  Clock::rep stalled = 0;
  size_t reads = 0;
  int stalls = 0;
  Clock::time_point last_stall{};
  while (stalls < kMostStalls) {
    std::this_thread::sleep_for(milliseconds(15));
    const Clock::rep last = g_last_frame.load(std::memory_order_acquire);
    const auto still =
        std::chrono::duration_cast<milliseconds>(Clock::now().time_since_epoch() - Clock::duration(last));
    if (last != stalled) {
      if (still < kReadAfter[0] || Clock::now() - last_stall < kBetweenStalls || host_pause::Recent()) {
        continue;
      }
      stalled = last;
      reads = 0;
      ++stalls;
      last_stall = Clock::now();
    }
    if (reads < kReadAfter.size() && still >= kReadAfter[reads] && !host_pause::Recent()) {
      ++reads;
      WriteThreads(still);
    }
  }
}

}  // namespace

void OnFrame() {
  g_last_frame.store(Clock::now().time_since_epoch().count(), std::memory_order_release);
  static const bool started = [] {
    std::thread(Watch).detach();
    return true;
  }();
  (void)started;
}

}  // namespace stall_trace
