#pragma once

#import <UIKit/UIKit.h>

#include <string>
#include <vector>

// Before the app initializes: adds the saved choices to the runtime's arguments, and to the Metal
// driver's own options.
void AppendGraphicsPreferences(std::vector<std::string>& arguments);
// Sets the Metal driver's output size and upscaling to the saved choice. UI thread, once the driver
// runs.
void ApplyPictureQuality();
// The HUD is shown unless this preference is set.
inline NSString* const kHideStatsPreference = @"HidePerformanceHUD";

// With `beforeLaunch`, for the launcher: the runtime has not registered its settings yet, so choices
// are only saved, and the options that need a running game are left out.
UIView* CreateGameSettingsPanel(BOOL beforeLaunch, BOOL showHUD,
                                void (^setHUDVisible)(BOOL), void (^close)(void));
