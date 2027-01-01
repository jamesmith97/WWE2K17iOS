// Checks roster_slots.h.
//   c++ -std=c++20 tests/roster_slots_test.cpp -o /tmp/roster_slots_test && /tmp/roster_slots_test

#include "../roster_slots.h"

#include <cstdio>
#include <vector>

namespace {

struct Tables {
  std::vector<uint8_t> records = std::vector<uint8_t>(roster::kRecords * roster::kRecordSize);
  std::vector<uint8_t> details = std::vector<uint8_t>(roster::kRecords * roster::kDetailSize);

  void Put(uint32_t slot, uint32_t number, uint8_t mark) {
    uint8_t* record = &records[slot * roster::kRecordSize];
    record[0] = number >> 8;
    record[1] = number;
    record[215] = mark;
    details[slot * roster::kDetailSize] = mark;
    details[slot * roster::kDetailSize + roster::kDetailSize - 1] = mark;
  }
  bool Is(uint32_t slot, uint32_t number, uint8_t mark) const {
    const uint8_t* record = &records[slot * roster::kRecordSize];
    return roster::Number(record) == number && record[215] == mark &&
           details[slot * roster::kDetailSize] == mark &&
           details[slot * roster::kDetailSize + roster::kDetailSize - 1] == mark;
  }
};

int failures = 0;
void Check(bool ok, const char* what) {
  if (!ok) {
    std::printf("FAILED: %s\n", what);
    ++failures;
  }
}

}  // namespace

int main() {
  Tables files, save;
  for (uint32_t i = 0; i < roster::kRecords; ++i) {
    files.Put(i, i + 300, 1);
    save.Put(i, i + 300, 2);
  }
  const auto keep = [&] {
    return roster::Keep(files.records.data(), files.details.data(), save.records.data(),
                        save.details.data());
  };
  Check(keep() == 0 && save.Is(141, 441, 2), "the same wrestlers stay as the save has them");

  files.Put(291, 963, 1);
  Check(keep() == 1 && save.Is(291, 963, 1), "an added wrestler is kept");
  Check(save.Is(290, 590, 2) && save.Is(292, 592, 2), "its neighbours stay");
  save.Put(291, 963, 3);
  Check(keep() == 0 && save.Is(291, 963, 3), "once saved, the save's own copy counts");
  files.Put(291, 591, 1);
  Check(keep() == 1 && save.Is(291, 591, 1), "a wrestler whose mod is gone goes too");

  files.Put(5, 9, 1);
  files.Put(340, 9, 1);
  files.Put(200, 0, 1);
  Check(keep() == 0, "created and downloaded wrestlers and empty records are left alone");
  if (failures == 0) {
    std::puts("ok");
  }
  return failures != 0;
}
