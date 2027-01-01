// What the launcher tells about the phone and the app: memory, and whether a newer build is out.

#pragma once

#import <Foundation/Foundation.h>

struct MemoryAllowance {
  // How much memory iOS lets this app use, in bytes.
  double limit;
  // How much of that it uses now.
  double used;
  // Whether the app was signed with the right to use more than usual, com.apple.developer.kernel.
  // increased-memory-limit. A sideloading tool can drop it.
  bool raised;
};
MemoryAllowance AppMemoryAllowance();

// The CFBundleVersion, which is the number of the GitHub Actions run that built the app.
NSInteger AppBuild();

// Asks GitHub for the newest finished build and answers on the main queue: its number, or 0 when
// that is not known. Sends nothing about the phone or the player.
void FindNewestBuild(void (^answer)(NSInteger build));
// The page to get a build from.
NSURL* BuildPage(NSInteger build);
