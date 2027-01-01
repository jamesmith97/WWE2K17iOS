// Enlarges the picture in the pass that puts it on the screen, for much less GPU time than MetalFX.

#pragma once

#import <Foundation/Foundation.h>

#include <cstddef>
#include <cstdint>

// Any thread. Takes effect with the next frame.
void SetSharpUpscale(bool enabled);

// 0 soft, 1 normal, 2 sharp, 3 very sharp. Any thread. Takes effect with the next frame.
void SetSharpness(uint32_t level);

// The picture's tone, each from -1 to 1 with 0 for the game's own. UI thread. Takes effect with the
// next frame, at any output size.
void SetTone(float brightness, float contrast, float saturation, float warmth);

// For the presenter, on the thread that draws: the id<MTLRenderPipelineState> to use in place of its
// bilinear one for a picture and an output of these widths, or nil to keep that one.
id SharpUpscalePipeline(id device, uint32_t pixelFormat, size_t pictureWidth, size_t outputWidth);
// With such a pipeline set on the id<MTLRenderCommandEncoder>, gives it the tone.
void SetPictureTone(id encoder);
