// The screen before the game: unpacks the disc image the player picks, checks the game's
// files, tells how the phone is doing, and opens the settings. It has its own window and runs before the runtime starts, so
// everything chosen here takes effect in the same launch.

#pragma once

#import <UIKit/UIKit.h>

@interface Launcher : NSObject

// Nil when the app has no scene to show a window in.
+ (instancetype)launcher;

// Returns the folder with the game's files once the player starts the game. The launcher then stays on
// screen, showing that the game is starting, until `dismiss`.
- (NSString*)waitForPlay;

- (void)dismiss;

// Says that the game did not start, and offers its log. Returns when the player closes it.
- (void)waitAfterFailure;

@end
