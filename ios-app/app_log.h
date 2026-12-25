// The log, Documents/logs/wwe2k17.log: the phone, the launcher's steps, memory while playing and
// crashes, and from the start of the game on the runtime's lines too. Each line of the app's is on
// disk as soon as it is written, so the last ones survive when iOS closes the app.
//
// There are two files at most. The next launch after the game was played moves the log to
// wwe2k17-backup.log and starts a new one; launches in which the game was not played add to the log
// they find, so opening the app again cannot push out the last time played.

#pragma once

#import <Foundation/Foundation.h>

// Before anything else: opens the log, describes the phone and starts noting crashes.
void StartAppLog(NSURL* documents);
// Any thread.
void AppLog(NSString* format, ...) NS_FORMAT_FUNCTION(1, 2);
// The app's memory, what iOS still allows, and the thermal state.
void AppLogStatus(NSString* when);
// Before the game starts: the log is worth keeping from now on.
void AppLogGame();
// Set by StartAppLog.
NSURL* AppLogFile();
// The backup, if there is one, then the log.
NSArray<NSURL*>* AppLogFiles();
