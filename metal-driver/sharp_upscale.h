// Enlarges the picture in the pass that puts it on the screen, for much less GPU time than MetalFX.

#pragma once

#import <Foundation/Foundation.h>

#include <cstddef>
#include <cstdint>

// Any thread. Takes effect with the next frame.
void SetSharpUpscale(bool enabled);

// 0 soft, 1 normal, 2 sharp, 3 very sharp. Any thread. Takes effect with the next frame.
void SetSharpness(uint32_t level);

// For the presenter, on the thread that draws: the id<MTLRenderPipelineState> to use in place of its
// bilinear one for a picture and an output of these widths, or nil to keep that one.
id SharpUpscalePipeline(id device, uint32_t pixelFormat, size_t pictureWidth, size_t outputWidth);
