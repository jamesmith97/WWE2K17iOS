#pragma once

#import <UIKit/UIKit.h>

#include <string>
#include <vector>

// On this phone's first launch: fills in the picture settings that suit its model.
void TuneForDevice();
// Before the app initializes: adds the saved choices to the runtime's arguments, and to the Metal
// driver's own options.
void AppendGraphicsPreferences(std::vector<std::string>& arguments);
// Sets the Metal driver's output size, upscaling and FXAA to the saved choices. UI thread, once the
// driver runs.
void ApplyPictureQuality();
// Simplifies the picture when the phone is hot, if the player lets it, and brings it back after.
// Every half a second while the game runs, with its frame rate. UI thread.
void SavePowerWhenHot(double fps);
// Whether the picture is being simplified now. UI thread.
bool SavingPower();
// The saved picture settings in a few words.
NSString* PictureSummary();
// The HUD is shown unless this preference is set.
inline NSString* const kHideStatsPreference = @"HidePerformanceHUD";

// With `beforeLaunch`, for the launcher: the runtime has not registered its settings yet, so choices
// are only saved, and the options that need a running game are left out.
UIView* CreateGameSettingsPanel(BOOL beforeLaunch, BOOL showHUD,
                                void (^setHUDVisible)(BOOL), void (^close)(void));
