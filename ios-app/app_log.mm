#import "app_log.h"

#import <UIKit/UIKit.h>

#include <array>
#include <csignal>
#include <cstdarg>
#include <cstring>
#include <utility>

#include <execinfo.h>
#include <fcntl.h>
#include <mach/mach.h>
#include <os/proc.h>
#include <sys/utsname.h>
#include <unistd.h>

namespace {
constexpr unsigned long long kLargestLog = 512 * 1024;
constexpr double kMegabyte = 1024.0 * 1024.0;

int g_file = -1;
NSURL* g_url = nil;

// Only functions that are safe inside a signal handler, with backtrace, which has been called once
// before so that it has nothing left to load.
void WriteCrash(int signalNumber, siginfo_t*, void*) {
  char line[] = "CRASH signal 00\n";
  line[13] = char('0' + signalNumber / 10 % 10);
  line[14] = char('0' + signalNumber % 10);
  write(g_file, line, sizeof(line) - 1);
  void* frames[64];
  backtrace_symbols_fd(frames, backtrace(frames, 64), g_file);
  // On return the fault happens again, or abort goes on, and iOS makes its own report.
  signal(signalNumber, SIG_DFL);
}

void WriteException(NSException* exception) {
  AppLog(@"EXCEPTION %@: %@\n%@", exception.name, exception.reason,
         [exception.callStackSymbols componentsJoinedByString:@"\n"]);
}

// The runtime puts its own handlers for the game's faults over these later, and hands on what is
// not the game's.
void NoteCrashes() {
  void* frame[1];
  backtrace(frame, 1);
  struct sigaction action{};
  action.sa_sigaction = WriteCrash;
  action.sa_flags = SA_SIGINFO;
  sigemptyset(&action.sa_mask);
  for (const int number : {SIGSEGV, SIGBUS, SIGFPE, SIGILL, SIGTRAP, SIGABRT}) {
    sigaction(number, &action, nullptr);
  }
  NSSetUncaughtExceptionHandler(WriteException);
}

void NoteEvents() {
  const std::array<std::pair<NSNotificationName, NSString*>, 5> events{{
      {UIApplicationDidReceiveMemoryWarningNotification, @"memory warning"},
      {UIApplicationDidEnterBackgroundNotification, @"in the background"},
      {UIApplicationWillEnterForegroundNotification, @"back in front"},
      {UIApplicationWillTerminateNotification, @"closing"},
      {NSProcessInfoThermalStateDidChangeNotification, @"thermal state changed"},
  }};
  for (const auto& [name, text] : events) {
    NSString* what = text;
    [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil
                                                usingBlock:^(NSNotification*) { AppLogStatus(what); }];
  }
}
}  // namespace

NSURL* AppLogFile() { return g_url; }

void AppLog(NSString* format, ...) {
  if (g_file < 0) {
    return;
  }
  va_list arguments;
  va_start(arguments, format);
  NSString* message = [[NSString alloc] initWithFormat:format arguments:arguments];
  va_end(arguments);
  NSString* time = [NSDateFormatter localizedStringFromDate:[NSDate date]
                                                  dateStyle:NSDateFormatterShortStyle
                                                  timeStyle:NSDateFormatterMediumStyle];
  const char* line = [NSString stringWithFormat:@"%@  %@\n", time, message].UTF8String;
  write(g_file, line, std::strlen(line));
}

void AppLogStatus(NSString* when) {
  task_vm_info_data_t info{};
  mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
  const bool known = task_info(mach_task_self(), TASK_VM_INFO, reinterpret_cast<task_info_t>(&info),
                               &count) == KERN_SUCCESS;
  AppLog(@"%@: memory %.0f MB, %.0f MB left, thermal state %ld", when,
         known ? info.phys_footprint / kMegabyte : -1.0, os_proc_available_memory() / kMegabyte,
         long(NSProcessInfo.processInfo.thermalState));
}

void StartAppLog(NSURL* documents) {
  NSFileManager* files = NSFileManager.defaultManager;
  NSURL* folder = [documents URLByAppendingPathComponent:@"logs"];
  [files createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:nil];
  g_url = [folder URLByAppendingPathComponent:@"app.log"];
  if ([files attributesOfItemAtPath:g_url.path error:nil].fileSize > kLargestLog) {
    [files removeItemAtURL:g_url error:nil];
  }
  g_file = open(g_url.fileSystemRepresentation, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0644);

  utsname system{};
  uname(&system);
  NSDictionary* disk = [files attributesOfFileSystemForPath:documents.path error:nil];
  AppLog(@"---- WWE 2K17 build %@, %s, iOS %@, %.1f GB memory, %.1f GB free storage",
         [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleVersion"], system.machine,
         UIDevice.currentDevice.systemVersion,
         NSProcessInfo.processInfo.physicalMemory / (1024 * kMegabyte),
         [disk[NSFileSystemFreeSize] doubleValue] / (1024 * kMegabyte));
  NoteCrashes();
  NoteEvents();
}
