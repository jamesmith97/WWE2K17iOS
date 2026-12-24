#pragma once

#import <UIKit/UIKit.h>

#include <string>
#include <vector>

void AppendGraphicsPreferences(std::vector<std::string>& arguments);
// The HUD is shown unless this preference is set.
inline NSString* const kHideStatsPreference = @"HidePerformanceHUD";

// With `beforeLaunch`, for the launcher: the runtime has not registered its settings yet, so choices
// are only saved, and the options that need a running game are left out.
UIView* CreateGameSettingsPanel(BOOL beforeLaunch, BOOL showHUD,
                                void (^setHUDVisible)(BOOL), void (^close)(void));
