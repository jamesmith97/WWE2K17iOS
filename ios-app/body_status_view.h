#pragma once

#import <UIKit/UIKit.h>

// A figure for each wrestler in the ring, whose head, body, arms and legs change colour as they get
// hurt: blue, yellow, orange, red. Hidden while no match is being played.
@interface BodyStatusView : UIView
// Reads the match again. Returns whether the view appeared, vanished or changed its width.
- (BOOL)refresh;
// The size that shows everyone, or fits `width`.
- (CGSize)sizeForWidth:(CGFloat)width;
@end
