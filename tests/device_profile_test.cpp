// Checks ios-app/device_profile.h.
//   c++ -std=c++20 tests/device_profile_test.cpp -o /tmp/device_profile_test && /tmp/device_profile_test

#include "../ios-app/device_profile.h"

#include <cstdio>
#include <string_view>

int main() {
  int failures = 0;
  const auto check = [&failures](bool ok, const char* what) {
    if (!ok) {
      std::printf("%s\n", what);
      ++failures;
    }
  };
  const auto is = [](const char* identifier, int quality, bool fxaa, bool multisampling,
                     std::string_view anisotropic) {
    const device::Profile profile = device::ProfileFor(identifier);
    return profile.pictureQuality == quality && profile.fxaa == fxaa &&
           profile.multisampling == multisampling &&
           profile.anisotropic == anisotropic;
  };
  check(is("iPhone12,1", 0, true, false, "0"), "iPhone 11");
  check(is("iPhone13,4", 0, true, false, "0"), "iPhone 12 Pro Max");
  check(is("iPhone14,7", 1, true, false, "2"), "iPhone 14");
  check(is("iPhone17,3", 1, true, false, "3"), "iPhone 16");
  check(is("iPhone19,7", 2, true, true, "3"), "iPhone 18 Pro Max");
  check(is("iPhone25,1", 2, true, true, "3"), "a later iPhone");
  check(is("iPad14,1", 1, true, false, "2"), "not an iPhone");
  check(is("iPhone", 1, true, false, "2"), "no number");
  check(device::Name("iPhone12,5") == "iPhone 11 Pro Max", "a known name");
  check(device::Name("iPhone25,1").empty(), "an unknown name");
  check(device::IsShortOfMemory(3'900'000'000), "4 GB");
  check(!device::IsShortOfMemory(5'900'000'000), "6 GB");
  std::printf(failures ? "%d failed\n" : "device profile: ok\n", failures);
  return failures != 0;
}
