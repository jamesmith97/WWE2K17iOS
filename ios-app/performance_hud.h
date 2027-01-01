#pragma once

#import <UIKit/UIKit.h>

// The panel in the top left corner: frame rate, memory, battery, clock and thermal state.
@interface PerformanceHUD : UIView
+ (CGSize)size;
- (void)updateWithFPS:(double)fps;
@end
