#pragma once

#import <UIKit/UIKit.h>

// Shows the game on a TV or monitor joined by cable or AirPlay, filling it, while the phone keeps the
// touch controls and the settings. Without this iOS only mirrors the phone, black bars and all.
@interface ExternalScreen : NSObject
// `picture` is the view the game is drawn in, inside `window`. `changed` hears whether the game is on
// the TV, on the main thread, each time that changes.
- (instancetype)initWithPicture:(UIView*)picture
                         window:(UIWindow*)window
                        changed:(void (^)(BOOL onTV))changed;
// Brings the picture back to the phone for good.
- (void)stop;
@end
