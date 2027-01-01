// The Mods folder in the app's Documents, which the Files app shows: the player's pictures in place
// of the game's textures, where the Metal driver does the work (metal-driver/texture_mods.h), and
// folders with files in place of the game's own (mod_files.h).

#pragma once

#import <UIKit/UIKit.h>

#include <string>

// Makes the folder and tells the driver of it. Before the game starts.
void ApplyMods(NSURL* documents);

// The folder to start the game from: `game` itself, or one of links to it and to the mods' files.
// After ApplyMods.
std::string GameWithMods(NSURL* documents, const std::string& game);

// For the launcher's settings.
UISwitch* ModsControl();
UILabel* ModsHelp();
NSArray<NSString*>* ModNames();
UISwitch* ModControl(NSString* name);
