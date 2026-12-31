// When a hot phone should get a simpler picture. iOS slows a hot phone's processors down, so a match
// that ran at 60 FPS falls to 40 after a few in a row, unless there is less to draw.

#pragma once

#include <algorithm>

class HeatSaver {
 public:
  // 0 is the player's own settings. 1 draws at most 1080 rows to the screen; 2 also leaves out the
  // edge smoothing and most of the crowd; 3 shows the 720p picture as it is.
  static constexpr int kMostSaving = 3;

  // `heat` is iOS's thermal state, 0 to 3. `fps` is the average since the last call and `aim` what
  // the game runs at when nothing holds it back. Time in seconds. Returns the saving to use now.
  int Update(double now, int heat, bool in_match, double fps, double aim) {
    const double passed = std::clamp(now - last_, 0.0, 1.0);
    last_ = now;
    // Cooler for a good while: one step back.
    cool_ = heat <= 1 ? cool_ + passed : 0.0;
    if (saving_ > 0 && cool_ >= kCoolSeconds) {
      --saving_;
      cool_ = 0.0;
      slow_ = 0.0;
      return saving_;
    }
    if (heat < 2) {
      slow_ = 0.0;
      return saving_;
    }
    // The first step hardly shows and keeps the phone from getting hotter, so it does not wait for
    // the speed to drop.
    if (saving_ == 0) {
      saving_ = 1;
      slow_ = 0.0;
      return saving_;
    }
    // Scenes other than the match run at 30 FPS by the game's own choice.
    if (in_match && fps > 0.0) {
      slow_ = fps < aim * kSlowShare ? slow_ + passed : std::max(0.0, slow_ - passed);
      if (slow_ >= kSlowSeconds && saving_ < kMostSaving) {
        ++saving_;
        slow_ = 0.0;
      }
    }
    return saving_;
  }

  // Recording the screen slows the game down for as long as it lasts, whatever the picture. What was
  // given up meanwhile comes back when it ends.
  void SetRecording(bool recording) {
    if (recording == recording_) {
      return;
    }
    recording_ = recording;
    if (recording) {
      before_recording_ = saving_;
    } else {
      saving_ = std::min(saving_, before_recording_);
    }
    slow_ = 0.0;
  }

  void Reset() { *this = {}; }

 private:
  static constexpr double kCoolSeconds = 60.0;
  static constexpr double kSlowSeconds = 6.0;
  static constexpr double kSlowShare = 0.92;

  int saving_ = 0;
  double last_ = 0.0;
  double cool_ = 0.0;
  double slow_ = 0.0;
  bool recording_ = false;
  int before_recording_ = 0;
};
