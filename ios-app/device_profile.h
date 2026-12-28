// The settings a phone starts with, from its model identifier (such as "iPhone12,1") and memory.
// No iOS types, so tests/device_profile_test.cpp can check it on any machine.

#pragma once

#include <charconv>
#include <cstdint>
#include <string_view>
#include <system_error>

namespace device {

struct Model {
  std::string_view identifier;
  std::string_view name;
};

// Every iPhone that runs iOS 26, which the Metal driver needs.
inline constexpr Model kModels[] = {
    {"iPhone12,1", "iPhone 11"},          {"iPhone12,3", "iPhone 11 Pro"},
    {"iPhone12,5", "iPhone 11 Pro Max"},  {"iPhone12,8", "iPhone SE 2"},
    {"iPhone13,1", "iPhone 12 mini"},     {"iPhone13,2", "iPhone 12"},
    {"iPhone13,3", "iPhone 12 Pro"},      {"iPhone13,4", "iPhone 12 Pro Max"},
    {"iPhone14,2", "iPhone 13 Pro"},      {"iPhone14,3", "iPhone 13 Pro Max"},
    {"iPhone14,4", "iPhone 13 mini"},     {"iPhone14,5", "iPhone 13"},
    {"iPhone14,6", "iPhone SE 3"},        {"iPhone14,7", "iPhone 14"},
    {"iPhone14,8", "iPhone 14 Plus"},     {"iPhone15,2", "iPhone 14 Pro"},
    {"iPhone15,3", "iPhone 14 Pro Max"},  {"iPhone15,4", "iPhone 15"},
    {"iPhone15,5", "iPhone 15 Plus"},     {"iPhone16,1", "iPhone 15 Pro"},
    {"iPhone16,2", "iPhone 15 Pro Max"},  {"iPhone17,1", "iPhone 16 Pro"},
    {"iPhone17,2", "iPhone 16 Pro Max"},  {"iPhone17,3", "iPhone 16"},
    {"iPhone17,4", "iPhone 16 Plus"},     {"iPhone17,5", "iPhone 16e"},
    {"iPhone18,1", "iPhone 17 Pro"},      {"iPhone18,2", "iPhone 17 Pro Max"},
    {"iPhone18,3", "iPhone 17"},          {"iPhone18,4", "iPhone Air"},
    {"iPhone18,5", "iPhone 17e"},         {"iPhone19,2", "iPhone 18 Pro"},
    {"iPhone19,3", "iPhone 18 Pro Max"},  {"iPhone19,4", "iPhone Duo"},
    {"iPhone19,7", "iPhone 18 Pro Max"},
};

// Empty for a model newer than the list.
constexpr std::string_view Name(std::string_view identifier) {
  for (const Model& model : kModels) {
    if (model.identifier == identifier) {
      return model.name;
    }
  }
  return {};
}

// The first number of the identifier, which goes up with the chip: 12 is A13, 19 is A20.
// 0 when it is not an iPhone.
inline int Generation(std::string_view identifier) {
  constexpr std::string_view kPrefix = "iPhone";
  int generation = 0;
  if (!identifier.starts_with(kPrefix)) {
    return 0;
  }
  identifier.remove_prefix(kPrefix.size());
  const auto [end, error] =
      std::from_chars(identifier.data(), identifier.data() + identifier.size(), generation);
  return error == std::errc() ? generation : 0;
}

struct Profile {
  int pictureQuality;       // 0: 720p, 1: enlarged to 1080p, 2: enlarged to the screen
  bool fxaa;
  bool multisampling;       // the game's own, which draws a scene up to four times
  const char* anisotropic;  // gpu.anisotropic_override: 0 off, 2 is 2x, 3 is 4x
};

inline Profile ProfileFor(std::string_view identifier) {
  const int generation = Generation(identifier);
  if (generation >= 18) {  // A19 and later
    return {2, true, true, "3"};
  }
  if (generation >= 16) {  // A17 Pro, A18
    return {1, true, false, "3"};
  }
  if (generation == 12 || generation == 13) {  // A13, A14
    return {0, true, false, "0"};
  }
  return {1, true, false, "2"};  // A15, A16, and anything that is not an iPhone
}

// Phones sold with 4 GB report a little less. iOS closes an app there at about half of that.
constexpr bool IsShortOfMemory(uint64_t bytes) { return bytes < (uint64_t{5} << 30); }

}  // namespace device
