// Keeps wrestlers that a mod adds to the game selectable with an existing save.
//
// The game's list of wrestlers is a table of 430 records in chEtc.pac. At start the game reads it
// from there, and then loading a save puts the save's own copy of the whole table in its place. So
// a wrestler in a slot that was empty when the save was made is gone again, and one whose mod was
// taken out stays. Before the save's copy goes in, the slots that hold another wrestler than the
// game's files do get the files' record. All other slots keep what the save says.
#pragma once

#include <cstdint>
#include <cstring>

namespace roster {

constexpr uint32_t kRecords = 430;
constexpr uint32_t kRecordSize = 216;  // starts with the wrestler's number, 2 bytes
constexpr uint32_t kDetailSize = 1332;
// Below are the 100 slots for created wrestlers, above those for downloaded ones.
constexpr uint32_t kFirst = 100;
constexpr uint32_t kEnd = 330;

inline uint32_t Number(const uint8_t* record) { return record[0] << 8 | record[1]; }

// Returns how many slots of the save changed. The details of a slot lie in a table of their own.
inline uint32_t Keep(const uint8_t* files, const uint8_t* file_details, uint8_t* save,
                     uint8_t* save_details) {
  uint32_t changed = 0;
  for (uint32_t i = kFirst; i < kEnd; ++i) {
    const uint8_t* record = files + i * kRecordSize;
    uint8_t* saved = save + i * kRecordSize;
    if (Number(record) == 0 || Number(record) == Number(saved)) {
      continue;
    }
    std::memcpy(saved, record, kRecordSize);
    std::memcpy(save_details + i * kDetailSize, file_details + i * kDetailSize, kDetailSize);
    ++changed;
  }
  return changed;
}

}  // namespace roster
