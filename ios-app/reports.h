// Bug reports: sends the last run's logs to the developer (tools/report-worker). Nothing is sent
// unless the player asks.
//
// Each report carries the logs, the player's note and pictures, the build, the phone's model, the iOS version and a
// random number that only tells one phone's reports from another's.

#pragma once

#import <UIKit/UIKit.h>

// From the game's start to its end. iOS closing the app in the background is no crash, so the note
// is taken back while the app is there.
void NoteGameRunning(bool running);
// Whether the last run ended in the middle of the game. True once for each such run.
bool TakeGameCrashed();

enum class ReportResult { kSent, kTooSoon, kFailed };
// Answers on the main queue; `number` is the report's, for a kSent one.
void SendReport(NSString* note, NSArray<NSData*>* pictures, bool crashed, NSArray<NSURL*>* logs,
                void (^answer)(ReportResult result, NSInteger number));
// As the server takes them: a JPEG, made smaller until it fits.
NSData* ReportPicture(UIImage* picture);
constexpr NSUInteger kReportPictures = 3;
