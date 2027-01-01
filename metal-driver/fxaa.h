// FXAA over the game's finished picture, before any upscaling.

#pragma once

#import <Foundation/Foundation.h>

// Any thread. Takes effect with the next frame.
void SetFxaa(bool enabled);

// For the presenter, on the thread that draws: the id<MTLComputePipelineState> to use in place of
// its plain copy, or nil when FXAA is off or unavailable.
id FxaaPipeline(id device);
