// A Settings row that records one frame of the running game: everything the graphics chip is given
// to draw it, and the finished picture. With it a drawing fault can be replayed and taken apart on
// another machine. The file holds the game's own textures and models, so it is only ever handed to
// the share sheet. Metal driver only.

#pragma once

#import <UIKit/UIKit.h>

UIView* CreateFrameCaptureRow(void);
