#import "background_shaders.h"
#import <Foundation/Foundation.h>

#include <algorithm>
#include <chrono>
#include <cstdint>
#include <cstdlib>
#include <format>
#include <string>
#include <string_view>
#include <vector>

#include <rex/app/title_app.h>
#include <rex/apu/audio_system.h>
#include <rex/logging/log_category.h>
#include <rex/ui/ui_system.h>

#include "wwe2k17_init.h"
#include "renderer_options.h"
#include "shader_store_seed.h"
#include "game_overlay.h"
#include "game_settings.h"
#include "launcher.h"
#include "app_log.h"
#include "metal_functions.h"
#include "external_screen.h"
#include "mods.h"
#include "reports.h"

#include <SDL3/SDL_hints.h>
#include <SDL3/SDL_main.h>

namespace {

// What installing the shipped shader store did, logged once logging is up.
std::vector<std::string> g_shader_store_seeding;

class Wwe2k17App final : public rex::app::TitleApp {
 public:
  Wwe2k17App() : TitleApp("wwe2k17", kPPCImageConfig) {
    wwe2k17::ConfigureShaders(background_shaders::Enabled(wwe2k17::kBackgroundByDefault));
  }

 protected:
  rex::Result<void> OnTitleLaunch(rex::kernel::TitleRuntime& title) override {
    for (const std::string& line : g_shader_store_seeding) {
      REXLOG_INFO("Shader store: {}", line);
    }
    return TitleApp::OnTitleLaunch(title);
  }
};

// The direct Metal driver, or else Vulkan on MoltenVK.
void AppendGraphicsDriver(std::vector<std::string>& settings) {
  if (UsesMetalDriver()) {
    settings.emplace_back("--gpu.driver=metal");
    return;
  }
  for (const char* setting : {
           "--gpu.driver=vulkan",
           "--gpu.vulkan.async_skip_incomplete_frames=false",
           "--gpu.anisotropic_override=-1",
       }) {
    settings.emplace_back(setting);
  }
}

// Whether the command line already says which disc to run, so there is nothing to ask.
bool NamesDisc(int argc, char** argv) {
  return std::any_of(argv + std::min(argc, 1), argv + argc, [](const char* argument) {
    return std::string_view(argument).starts_with("--title.game_root=");
  });
}

}  // namespace

int main(int argc, char** argv) {
  @autoreleasepool {
    NSURL* documents = [[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory
                                                            inDomains:NSUserDomainMask].firstObject;
    const char* path = documents.fileSystemRepresentation;
    if (!path) {
      NSLog(@"WWE 2K17 could not find the app's Documents directory.");
      return 1;
    }

    const std::string root(path);
    std::string disc = root + "/WWE 2K17.iso";
    StartAppLog(documents);
    TuneForDevice();
    // Before anything reads the preferences, which the player can change in the launcher.
    Launcher* launcher = NamesDisc(argc, argv) ? nil : [Launcher launcher];
    if (launcher) {
      disc = [launcher waitForPlay].fileSystemRepresentation;
    }
    ApplyMods(documents);
    disc = GameWithMods(documents, disc);
    std::vector<std::string> settings{
        "--app.root=" + root,
        "--title.game_root=" + disc,
        "--ui.sdl.high_pixel_density=false",
        "--apu.driver=remoteio",
        // Each pad is a player of its own, in the order they connect. The touch controls are
        // always the first player's (runtime-patches/0021-second-pad.patch).
        "--hid.shared_pads=false",
        // Xbox system dialogs (keyboard, message boxes) answer with their default instead of
        // showing the runtime's window, which touch and gamepad input do not reach.
        "--kernel.headless=true",
        std::string("--log.file_name=") + AppLogFile().fileSystemRepresentation,
    };
    AppendGraphicsDriver(settings);
    AppendGraphicsPreferences(settings);
    for (int i = 1; i < argc; ++i) {
      settings.emplace_back(argv[i]);
    }
    std::string chosen;
    for (const std::string& setting : settings) {
      chosen += " " + setting;
    }
    const char* metalOptions = std::getenv("REX_METAL_OPTIONS");
    AppLogGame();
    AppLog(@"starting the game:%s", chosen.c_str());
    AppLog(@"Metal options: %s", metalOptions ? metalOptions : "none");
    AppLog(@"picture: %@", PictureSummary());
    {
      const auto start = std::chrono::steady_clock::now();
      g_shader_store_seeding = shader_store::SeedFromBundle();
      g_shader_store_seeding.push_back(std::format(
          "seeding took {} ms", std::chrono::duration_cast<std::chrono::milliseconds>(
                                    std::chrono::steady_clock::now() - start)
                                    .count()));
    }
    SDL_SetHint(SDL_HINT_ORIENTATIONS, "LandscapeLeft LandscapeRight");
    Wwe2k17App game;
    bool launched = false;
    if (game.Init(rex::CLIArgList::Parse(settings))) {
      GameOverlay* overlay = nil;
      ExternalScreen* tv = nil;
      if (const auto window = game.GetUI().GetNativeWindow();
          window && window->type == rex::NativeWindow::Type::kUIKit) {
        UIWindow* uiWindow = (__bridge UIWindow*)window->window;
        overlay = [[GameOverlay alloc] initWithGraphics:game.GetGraphics()];
        overlay.frame = uiWindow.bounds;
        [uiWindow addSubview:overlay];
        // The layer's delegate is the view it belongs to.
        const id picture = ((__bridge CALayer*)window->layer).delegate;
        if ([picture isKindOfClass:UIView.class]) {
          __weak GameOverlay* weakOverlay = overlay;
          tv = [[ExternalScreen alloc] initWithPicture:picture
                                                window:uiWindow
                                               changed:^(BOOL onTV) { [weakOverlay setGameOnTV:onTV]; }];
        }
      }
      if (game.LaunchTitle()) {
        launched = true;
        NoteGameRunning(true);
        [launcher dismiss];
        AppLogStatus(@"the game is running");
        auto statusReport = std::chrono::steady_clock::now();
        auto audioReport = std::chrono::steady_clock::now();
        uint64_t audioUnderruns = 0;
        while (game.RunFrame()) {
          @autoreleasepool {
            [overlay refresh];
          }
          // Every 5 s, log mix periods in which a game audio stream had nothing queued.
          if (const auto now = std::chrono::steady_clock::now();
              now - audioReport >= std::chrono::seconds(5)) {
            const rex::apu::AudioStats stats = game.GetAudio().GetStats();
            if (stats.underruns != audioUnderruns) {
              REXLOG_INFO("Audio: {} empty stream periods in the last 5 s; {} streams, {} frames "
                          "queued, latency {} us",
                          stats.underruns - audioUnderruns, stats.open_streams,
                          stats.queued_frames, stats.latency_us);
              audioUnderruns = stats.underruns;
            }
            audioReport = now;
            if (now - statusReport >= std::chrono::seconds(30)) {
              AppLogStatus(@"playing");
              statusReport = now;
            }
          }
        }
      }
      [tv stop];
      [overlay disconnect];
    }
    NoteGameRunning(false);
    AppLog(launched ? @"the game ended" : @"the game did not start");
    const int status = game.Shutdown();
    if (!launched && launcher) {
      [launcher waitAfterFailure];
      std::exit(1);
    }
    return status;
  }
}
