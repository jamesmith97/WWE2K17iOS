// The Mods folder in the app's Documents, which the Files app shows: the player's pictures in place
// of the game's textures, and the game's textures as pictures to start from. The Metal driver does
// the work (metal-driver/texture_mods.h).

#pragma once

#import <UIKit/UIKit.h>

// Makes the folder and tells the driver of it. Before the game starts.
void ApplyMods(NSURL* documents);

// For the launcher's settings.
UISwitch* ModsControl();
UISwitch* TextureDumpControl();
UILabel* ModsHelp();
