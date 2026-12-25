#import "device_status.h"

#include <algorithm>
#include <cstdint>
#include <cstring>
#include <string_view>
#include <vector>

#include <mach/mach.h>
#include <os/proc.h>
#include <unistd.h>

// In the system library, without a public header.
extern "C" int csops(pid_t pid, unsigned int operation, void* buffer, size_t size);

namespace {
NSString* const kRuns =
    @"https://api.github.com/repos/jamesmith97/WWE2K17iOS/actions/workflows/ios.yml/runs"
     "?status=success&per_page=1";
NSString* const kBuilds = @"https://github.com/jamesmith97/wwe2k17-ios-build/releases";

// The entitlements in the app's signature, as the text of a property list. Empty if not available.
std::vector<char> Entitlements() {
  constexpr unsigned int kEntitlementsBlob = 7;  // CS_OPS_ENTITLEMENTS_BLOB
  constexpr size_t kHeader = 8;                  // a magic number and the length
  std::vector<char> blob(64 * 1024);
  if (csops(getpid(), kEntitlementsBlob, blob.data(), blob.size()) != 0) {
    return {};
  }
  uint32_t length = 0;
  std::memcpy(&length, blob.data() + 4, sizeof(length));
  length = std::min<uint32_t>(__builtin_bswap32(length), uint32_t(blob.size()));
  return length <= kHeader ? std::vector<char>{}
                           : std::vector<char>(blob.begin() + kHeader, blob.begin() + length);
}

bool HasRaisedLimit() {
  const std::vector<char> text = Entitlements();
  if (text.empty()) {
    return false;
  }
  NSDictionary* entitlements = [NSPropertyListSerialization
      propertyListWithData:[NSData dataWithBytes:text.data() length:text.size()]
                   options:NSPropertyListImmutable
                    format:nil
                     error:nil];
  return [entitlements isKindOfClass:NSDictionary.class] &&
         [entitlements[@"com.apple.developer.kernel.increased-memory-limit"] boolValue];
}
}  // namespace

MemoryAllowance AppMemoryAllowance() {
  task_vm_info_data_t info{};
  mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
  const bool known = task_info(mach_task_self(), TASK_VM_INFO, reinterpret_cast<task_info_t>(&info),
                               &count) == KERN_SUCCESS;
  const double used = known ? double(info.phys_footprint) : 0;
  return {double(os_proc_available_memory()) + used, used, HasRaisedLimit()};
}

NSInteger AppBuild() {
  return [[NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleVersion"] integerValue];
}

void FindNewestBuild(void (^answer)(NSInteger build)) {
  NSURLRequest* request = [NSURLRequest requestWithURL:[NSURL URLWithString:kRuns]
                                           cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                       timeoutInterval:15];
  [[NSURLSession.sharedSession
      dataTaskWithRequest:request
        completionHandler:^(NSData* data, NSURLResponse*, NSError*) {
          NSInteger build = 0;
          id reply = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
          if ([reply isKindOfClass:NSDictionary.class]) {
            NSArray* runs = reply[@"workflow_runs"];
            if ([runs isKindOfClass:NSArray.class] && runs.count > 0) {
              id number = runs[0][@"run_number"];
              build = [number isKindOfClass:NSNumber.class] ? [number integerValue] : 0;
            }
          }
          dispatch_async(dispatch_get_main_queue(), ^{ answer(build); });
        }] resume];
}

NSURL* BuildPage(NSInteger build) {
  return [NSURL URLWithString:[NSString stringWithFormat:@"%@/tag/build-%ld", kBuilds, long(build)]];
}
