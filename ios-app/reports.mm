#import "reports.h"

#include <algorithm>

#include <sys/utsname.h>

#include "app_log.h"

namespace {
NSString* const kServer = @"https://wwe2k17-reports.nanthawatcharoenpon-nc.workers.dev/report";
NSString* const kGameRunning = @"GameRunning";
NSString* const kDevice = @"ReportDevice";
// Of each log. What went wrong is at the end; the phone and the settings are at the beginning.
constexpr NSUInteger kLogEnd = 180 * 1024;
constexpr NSUInteger kLogStart = 16 * 1024;
// The server takes 700,000 characters of Base64, which is a third more than the picture.
constexpr NSUInteger kLargestPicture = 500'000;

NSString* Device() {
  NSUserDefaults* defaults = NSUserDefaults.standardUserDefaults;
  NSString* device = [defaults stringForKey:kDevice];
  if (device.length != 32) {
    device = [[NSUUID.UUID.UUIDString stringByReplacingOccurrencesOfString:@"-" withString:@""] lowercaseString];
    [defaults setObject:device forKey:kDevice];
  }
  return device;
}

NSString* Text(NSData* data) {
  // A cut may fall inside a character, which UTF-8 decoding of the whole would refuse.
  return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]
             ?: [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding] ?: @"";
}

NSString* Shortened(NSURL* log) {
  NSData* data = [NSData dataWithContentsOfURL:log options:NSDataReadingMappedIfSafe error:nil];
  if (data.length <= kLogStart + kLogEnd) {
    return Text(data ?: NSData.data);
  }
  return [NSString stringWithFormat:@"%@\n[...]\n%@",
      Text([data subdataWithRange:NSMakeRange(0, kLogStart)]),
      Text([data subdataWithRange:NSMakeRange(data.length - kLogEnd, kLogEnd)])];
}
}  // namespace

void NoteGameRunning(bool running) {
  static bool started = false;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    const auto note = [](NSNotificationName name, BOOL here) {
      [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil
                                                  usingBlock:^(NSNotification*) {
        if (started) {
          [NSUserDefaults.standardUserDefaults setBool:here forKey:kGameRunning];
        }
      }];
    };
    note(UIApplicationDidEnterBackgroundNotification, NO);
    note(UIApplicationWillEnterForegroundNotification, YES);
    note(UIApplicationWillTerminateNotification, NO);
  });
  started = running;
  [NSUserDefaults.standardUserDefaults setBool:running forKey:kGameRunning];
}

bool TakeGameCrashed() {
  NSUserDefaults* defaults = NSUserDefaults.standardUserDefaults;
  const bool crashed = [defaults boolForKey:kGameRunning];
  [defaults removeObjectForKey:kGameRunning];
  return crashed;
}

NSData* ReportPicture(UIImage* picture) {
  NSData* data = nil;
  for (CGFloat side = 1600; side >= 400; side /= 2) {
    const CGSize size = picture.size;
    const CGFloat scale = std::min(1.0, side / std::max({size.width, size.height, 1.0}));
    const CGRect frame = CGRectMake(0, 0, size.width * scale, size.height * scale);
    UIGraphicsImageRendererFormat* format = [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = 1;
    format.opaque = YES;
    data = [[[UIGraphicsImageRenderer alloc] initWithSize:frame.size format:format]
        JPEGDataWithCompressionQuality:0.7
                               actions:^(UIGraphicsImageRendererContext*) { [picture drawInRect:frame]; }];
    if (data.length <= kLargestPicture) {
      return data;
    }
  }
  return nil;
}

void SendReport(NSString* note, NSArray<NSData*>* pictures, bool crashed, NSArray<NSURL*>* logs,
                void (^answer)(ReportResult result, NSInteger number)) {
  NSMutableString* log = [NSMutableString string];
  for (NSURL* file in logs) {
    [log appendFormat:@"==== %@\n%@\n", file.lastPathComponent, Shortened(file)];
  }
  NSMutableArray<NSString*>* encoded = [NSMutableArray array];
  for (NSData* picture in pictures) {
    [encoded addObject:[picture base64EncodedStringWithOptions:0]];
  }
  utsname system{};
  uname(&system);
  NSDictionary* report = @{
    @"device" : Device(),
    @"kind" : crashed ? @"crash" : @"manual",
    @"note" : note ?: @"",
    @"build" : [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"",
    @"model" : @(system.machine),
    @"ios" : UIDevice.currentDevice.systemVersion,
    @"log" : log,
    @"pictures" : encoded,
  };
  NSMutableURLRequest* request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:kServer]];
  request.HTTPMethod = @"POST";
  request.timeoutInterval = 60;
  [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
  request.HTTPBody = [NSJSONSerialization dataWithJSONObject:report options:0 error:nil];
  [[NSURLSession.sharedSession
      dataTaskWithRequest:request
        completionHandler:^(NSData* data, NSURLResponse*, NSError* error) {
          id reply = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
          ReportResult result = ReportResult::kFailed;
          NSInteger number = 0;
          if ([reply isKindOfClass:NSDictionary.class]) {
            if ([reply[@"ok"] boolValue]) {
              result = ReportResult::kSent;
              number = [reply[@"id"] integerValue];
            } else if ([reply[@"reason"] isEqual:@"slow"]) {
              result = ReportResult::kTooSoon;
            }
          }
          AppLog(@"bug report: number %ld, answer %@", long(number),
                 error ? error.localizedDescription : reply);
          dispatch_async(dispatch_get_main_queue(), ^{ answer(result, number); });
        }] resume];
}
