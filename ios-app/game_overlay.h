#pragma once

#import <UIKit/UIKit.h>

namespace rex::gpu {
class IGraphicsSystem;
}

@interface GameOverlay : UIView
- (instancetype)initWithGraphics:(rex::gpu::IGraphicsSystem&)graphics;
- (void)refresh;
// While the game is on a TV, this screen holds only the controls.
- (void)setGameOnTV:(BOOL)onTV;
- (void)disconnect;
@end
