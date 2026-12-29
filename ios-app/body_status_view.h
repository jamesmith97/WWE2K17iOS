#pragma once

#import <UIKit/UIKit.h>

// A figure for each wrestler in the ring, whose head, body, arms and legs change colour as they get
// hurt: blue, yellow, orange, red. A part blinks when it is hit. One view holds every other
// wrestler, for a corner of the screen: the first, third and fifth from the left edge, or the
// others from the right edge. Hidden while it has none to show.
@interface BodyStatusView : UIView
// Reads the match again. Returns whether the view appeared, vanished or changed its width.
- (BOOL)refresh;
- (instancetype)initOnRight:(BOOL)right;
// The size that shows all of its wrestlers.
@property(nonatomic, readonly) CGSize fullSize;
@end
