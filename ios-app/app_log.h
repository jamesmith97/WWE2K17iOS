// The app's own log, Documents/logs/app.log: the phone, the launcher's steps, memory while playing
// and crashes. The runtime's log beside it starts only with the game. Each line is on disk as soon
// as it is written, so the last ones survive when iOS closes the app.

#pragma once

#import <Foundation/Foundation.h>

// Before anything else: opens the log, describes the phone and starts noting crashes.
void StartAppLog(NSURL* documents);
// Any thread.
void AppLog(NSString* format, ...) NS_FORMAT_FUNCTION(1, 2);
// The app's memory, what iOS still allows, and the thermal state.
void AppLogStatus(NSString* when);
// Set by StartAppLog.
NSURL* AppLogFile();
