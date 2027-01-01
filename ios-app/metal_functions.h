// The Metal driver's own functions for the app (the extern "C" ones at the end of
// metal-driver/metal_driver.mm). It is a module the runtime loads, so they are found by name.

#pragma once

#import <Foundation/Foundation.h>

#include <dlfcn.h>

#include <cstdlib>
#include <string_view>

inline NSString* MetalDriverPath() {
  return [NSBundle.mainBundle.privateFrameworksPath
      stringByAppendingPathComponent:@"librexgpu-xenos-metal.dylib"];
}

// Whether the game draws with the direct Metal driver: when the app bundles it, unless
// WWE2K17_GPU=vulkan is set in the environment.
inline bool UsesMetalDriver() {
  const char* choice = std::getenv("WWE2K17_GPU");
  return !(choice && std::string_view(choice) == "vulkan") &&
         [NSFileManager.defaultManager fileExistsAtPath:MetalDriverPath()];
}

// Null until the runtime has loaded the driver, or when it is not in use.
template <typename Function>
Function MetalFunction(const char* name) {
  // Only a handle to the copy the runtime already loaded.
  static void* driver = nullptr;
  if (!driver) {
    driver = dlopen(MetalDriverPath().fileSystemRepresentation, RTLD_NOLOAD | RTLD_LAZY);
  }
  return driver ? reinterpret_cast<Function>(dlsym(driver, name)) : nullptr;
}
