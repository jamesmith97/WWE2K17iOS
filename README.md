<div align="center">

# WWE2K17iOS

**WWE 2K17 for Xbox 360, recompiled to native ARM64 and rendered with Metal on an iPhone.**

![Platform](https://img.shields.io/badge/platform-iOS%2026-black)
![CPU](https://img.shields.io/badge/CPU-native%20ARM64-blue)
![Graphics](https://img.shields.io/badge/graphics-direct%20Metal-orange)
![Frame rate](https://img.shields.io/badge/iPhone%20Duo-60%20FPS-brightgreen)
![Status](https://img.shields.io/badge/status-experimental-yellow)

</div>

This is an experimental static recompilation of the Xbox 360 release of WWE 2K17, built with [ReXGlue](https://github.com/rexglue/rexglue-sdk). The game's PowerPC code is translated to C++ ahead of time and compiled for the phone, so no CPU is emulated at run time. Graphics go straight to Metal through the [XeniOS](https://github.com/xenios-jp/XeniOS) renderer. On an iPhone Duo the menus and a One on One match run at the game's 60 FPS cap.

This repository holds only the build recipe, the iOS app shell, the Metal driver glue and the runtime patches. It contains no game code or assets. You need your own disc image and your own iOS signing.

## Contents

- [Status](#status)
- [How it works](#how-it-works)
- [What you need](#what-you-need)
- [Build](#build)
- [Install and run](#install-and-run)
- [Controls, HUD and settings](#controls-hud-and-settings)
- [Performance](#performance)
- [Technical notes](#technical-notes)
- [Repository layout](#repository-layout)
- [License](#license)

## Status

| Area | State |
| --- | --- |
| Boot, logos, title screen, first-run save creation, main menu | Working on macOS and on an iPhone Duo |
| One on One matches | One match played on the iPhone Duo; on macOS a Normal match at WrestleMania and a Hell in a Cell match at the Raw arena, each with both entrances, played to the result screen and back to the menus |
| Saves | Created on the first launch and loaded on the next one on macOS |
| Frame rate | 60 FPS, the game's cap, in the menus and in 38 of 42 match windows on the iPhone Duo, 58.9–59.6 in the other four; see [Performance](#performance) |
| Shaders | Compiled before first use, and every stored pipeline built behind a progress screen at launch, see [Shader compilation](#shader-compilation) |

### Known issues

- In the phone's match the GPU was 80–91% busy, against 22–32% in the Mac's matches, so there is little headroom left at 60 FPS. The phone reached thermal state 1 near the end of a 5.5-minute session; longer sessions on a hot phone have not been measured.
- A shader the bundled store does not hold is compiled the first time it is drawn, which pauses that frame. Each one pauses only once on a device. The store covers what was played: the menus, the WrestleMania and Raw arenas, a Hell in a Cell cage and the entrances of Brock Lesnar, Roman Reigns and Cesaro. Other arenas, entrances, match types and modes are not recorded.
- Tag team, multi-man, Royal Rumble and other match types, Universe, MyCareer, Creations and the shop have not been tried. Entrances have been seen on macOS only.
- The touch layout is arranged for this game's controls but has not been tried on a phone yet.

## How it works

```mermaid
flowchart LR
    A[default.xex<br/>PowerPC] -->|ReXGlue codegen| B[594 C++ files]
    B -->|clang, ARM64| C[Native game code]
    C --> D[ReXGlue runtime<br/>kernel, XAM, files, audio, input]
    C --> E[Xenos GPU emulation]
    E -->|direct Metal driver| F[iPhone GPU]
```

| Layer | Approach |
| --- | --- |
| CPU | Recompiled ahead of time to native ARM64. Nothing is interpreted or JIT-compiled. |
| GPU | Emulated. Xbox 360 graphics commands and shaders are translated straight to Metal by the bundled driver. |
| System | Reimplemented. ReXGlue provides the Xbox kernel, XAM, file system, audio and input. |

### Direct Metal driver

The app renders straight to Metal, without Vulkan or MoltenVK, using the XeniOS renderer packaged as a ReXGlue graphics driver in [metal-driver](metal-driver). It is the driver from [RivalsiOS](https://github.com/ibuhs/RivalsiOS) and [CODMW3iOS](https://github.com/ibuhs/CODMW3iOS), with one addition: it can build every stored pipeline before the game starts. The driver needs iOS 26.

When the driver is bundled the app uses it. Without it, or with `WWE2K17_GPU=vulkan` in the environment, the app falls back to ReXGlue's Vulkan driver on MoltenVK. That path has not been tested with this game.

## What you need

- An Apple Silicon Mac with Xcode, CMake, Ninja and Python 3.9 or later
- The [ReXGlue 0.13.1](https://github.com/rexglue/rexglue-sdk/releases/tag/v0.13.1) macOS ARM64 SDK
- The [MoltenVK 1.4.2](https://github.com/KhronosGroup/MoltenVK/releases/expanded_assets/v1.4.2) iOS release, which the runtime links
- A [XeniOS](https://github.com/xenios-jp/XeniOS) checkout built for iOS, for the Metal driver
- Your own WWE 2K17 disc image in the revision below
- An iOS development signing identity, or another way to sideload

### Verified disc revision

| Field | Value |
| --- | --- |
| Release | WWE 2K17, USA/Europe |
| Title ID | `545408BA` |
| Media ID | `4F44F525` |
| Executable version | `0.0.0.1` |
| Executables | `default.xex` only |

[disc-manifest.json](disc-manifest.json) pins the hash of `default.xex`. `stage.py` refuses any other revision.

## Build

All commands run from the repository root. Everything generated lands in `local/`, which git ignores. Keep it private: it holds the original executable, the generated C++, the compiled game code and any recorded shaders.

### 1. Translate the game code

```sh
rexglue_sdk='/path/to/extracted/rexglue-sdk'
python3 stage.py '/path/to/WWE 2K17.iso'
cd local && "$rexglue_sdk/bin/rexglue" codegen wwe2k17_manifest.toml && cd ..
python3 tools/keep_shared_registers.py local/generated/default
```

`stage.py` verifies the disc revision and the executable's hash, then stages it. It also takes a `default.xex` already extracted from the disc. Code generation writes 594 C++ files in about 11 seconds.

### 2. Build the iOS runtime

The released ReXGlue 0.13.1 libraries target macOS, so the runtime is built from source with the [runtime patches](runtime-patches) applied. Set `moltenvk_ios` to the full path of `static/MoltenVK.xcframework/ios-arm64/libMoltenVK.a` in the MoltenVK package.

```sh
git clone --branch v0.13.1 --recurse-submodules \
  https://github.com/rexglue/rexglue-sdk.git local/rexglue-source
for patch in runtime-patches/*.patch; do
  git -C local/rexglue-source apply "$PWD/$patch" || break
done
moltenvk_ios='/path/to/ios-arm64/libMoltenVK.a'
ios_sdk=$(xcrun --sdk iphoneos --show-sdk-path)
cmake -S local/rexglue-source -B local/rexglue-source/out/build/ios-arm64 -G Ninja \
  -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT=iphoneos \
  -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=18.0 \
  -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY -DCMAKE_MACOSX_BUNDLE=OFF \
  -DCMAKE_BUILD_TYPE=Release -DREXGLUE_BUILD_TESTS=OFF -DREXGLUE_ENABLE_TRACY=OFF \
  -DIconv_IS_BUILT_IN=OFF -DIconv_LIBRARY="$ios_sdk/usr/lib/libiconv.tbd" \
  -DREXGLUE_IOS_MOLTENVK_LIBRARY="$moltenvk_ios"
cmake --build local/rexglue-source/out/build/ios-arm64 --parallel 8 --target \
  rexapp rexxam rexxbdm rexfilesystem rexapu rexhid rexui rexgpu-xenos-vulkan \
  rexapu-sdl3 rexhid-sdl3 rexui-sdl3
```

The app expects the finished `.dylib` files in `local/rexglue-source/out/ios-arm64`.

### 3. Build the Metal driver

The driver compiles the XeniOS graphics sources, unmodified except for a few places: the presenter, for FXAA, for sharp upscaling and for not drawing while the app is away ([presenter.patch](metal-driver/presenter.patch)); the command processor, which times render passes and waits while the app is away ([host_pause.h](metal-driver/host_pause.h)); the texture cache, for mods ([texture-cache.patch](metal-driver/texture-cache.patch)), the argument binder, to bind cube textures as the shaders declare them, a later XeniOS fix ([argument-binder.patch](metal-driver/argument-binder.patch)), the transfer and resolve encoders, to make at the start the pipelines they made while drawing before ([made_pipelines.h](metal-driver/made_pipelines.h)) and those known to be needed ([known_pipelines.h](metal-driver/known_pipelines.h)), and the render target cache, for passes no taller than the clear that begins them ([render-target-cache.patch](metal-driver/render-target-cache.patch)), against the stand-in headers in [metal-driver/shim](metal-driver/shim) and links XeniOS's own static libraries. Build XeniOS for iOS first, following its instructions, with Ninja in Release mode. This project was built against XeniOS commit `0761cac`. That commit is not in the public repository; the GitHub build uses `f91acfe15`.

```sh
XENIOS_SOURCE='/path/to/XeniOS' \
XENIOS_BUILD='/path/to/XeniOS/ios-release-build' \
REXGLUE_SDK="$rexglue_sdk" \
  metal-driver/build-ios.sh
```

The result is `local/xenios-gpu/ios/librexgpu-xenos-metal.dylib`.

### 4. Build the app

```sh
cmake -S ios-app -B local/build-ios -G Ninja \
  -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT=iphoneos \
  -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=18.0 \
  -DCMAKE_BUILD_TYPE=Release -DREXGLUE_RECOMP_OPTIMIZATION=O2 \
  -DREXGLUE_SDK="$rexglue_sdk" -DREXGLUE_IOS_SOURCE="$PWD/local/rexglue-source" \
  -DWWE2K17_METAL_DRIVER="$PWD/local/xenios-gpu/ios/librexgpu-xenos-metal.dylib"
cmake --build local/build-ios --parallel 8
```

**Shader store.** Any `*.xsh` and `*.xpso` files in `local/shader-store` are copied into the app, and the app adds them to its shader cache at launch, see [Shader compilation](#shader-compilation). The folder is optional. Its files hold the game's own shader code, so they stay private like the rest of `local/`.

### Building without a Mac

[.github/workflows/ios.yml](.github/workflows/ios.yml) builds the app on GitHub's Macs, which are free for a public repository. The app holds the game's translated code, so the game's files and the finished IPA stay in a separate private repository, `wwe2k17-ios-build` under the same owner:

1. In the private repository, create a release tagged `game-input` and attach the `default.xex` from your own disc, as it is or zipped as `default.zip`.
2. Create a [fine-grained token](https://github.com/settings/personal-access-tokens/new) limited to the private repository, with **Contents: Read and write**, and save it in this repository as an Actions secret named `RELEASE_TOKEN`.
3. Run the **iOS app** workflow. Each run adds a release with the IPA to the private repository.

The IPA is signed ad hoc and has to be signed again by the tool that installs it.

### Windowed macOS build for testing

`stage.py` also copies [mac-app](mac-app), [game_fixes.cpp](game_fixes.cpp) and [renderer_options.h](renderer_options.h) into `local/`, which makes `local/` a buildable source tree for the same translated code. It is the quickest way to check a change before touching a phone. For Metal on the Mac, build XeniOS for macOS, run `metal-driver/build-mac.sh` with the same variables as above, and copy `local/xenios-gpu/librexgpu-xenos-metal.dylib` next to the executable. The SDK's build step does not copy it.

```sh
cmake -S local -B local/build-mac -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_OSX_ARCHITECTURES=arm64 -DREXGLUE_RECOMP_OPTIMIZATION=O2 \
  -Drexglue_DIR="$rexglue_sdk/lib/cmake/rexglue"
cmake --build local/build-mac --parallel 10
local/build-mac/wwe2k17 --app.root="$PWD/local/mac-run" \
  --title.game_root='/path/to/WWE 2K17.iso' \
  --gpu.driver=metal --apu.mute=true --ui.fullscreen=false \
  --hid.shared_pads=true --kernel.headless=true
```

**Scripted gamepad.** With `WWE2K17_INPUT=/path/to/input.txt` in the environment, the macOS build attaches a virtual gamepad and plays that file whenever it appears, then deletes it: one command per line, such as `a 0.1`, `stick-up+a 0.2`, `hold rt` or `wait 2` ([mac-app/input_script.cpp](mac-app/input_script.cpp)). It drives the game without keyboard focus.

## Install and run

1. Sign `local/build-ios/wwe2k17.app` with your development identity, or sideload it. The bundle ID is `org.wwe2k17recomp.ios`. The bundle contains compiled game code, so keep it with your private build outputs.
2. Launch **WWE 2K17** from the home screen. The launcher opens first: tap **เลือกไฟล์ ISO** (Choose ISO) and pick the disc image in Files, or move the `.iso` to **On My iPhone > WWE 2K17** there. The launcher checks that it is the supported revision and not cut off, and unpacks it into the **Game** folder in the same place. That needs as much free space as the game's files take. A folder unpacked on a computer can also be copied there as **Game**.
3. Then **เข้าสังเวียน** (Enter the ring) starts the game. The first launch builds the stored shaders behind a **กำลังเตรียมเชเดอร์** (Preparing shaders) screen.

**ไฟล์เกม** (Game files) unpacks a disc again, compares every byte with what was unpacked, and deletes disc images that are no longer needed. Files replaced in **Game** itself still work, and the check lists them as changed. **อัปเดต** (Update) asks GitHub for the number of the newest build and opens its page; it cannot install it. The launcher also tells whether the app was signed with the raised memory limit; tapping that opens the numbers, what it means and how to get it.

The launcher also opens **ตั้งค่า** (Settings), where every choice takes effect in the same launch, and **แจ้งบัค** (Report a bug), which sends a note, up to three pictures and the logs straight to the developer's [server](tools/report-worker). It also opens by itself after the game closed while being played; nothing is sent until the player taps send. There are at most two log files, in `Documents/logs`. `wwe2k17.log` holds the latest use of the app, and the launch after a game was played moves it to `wwe2k17-backup.log`; opening the app without playing leaves the backup alone. The log holds the runtime's lines and the app's own: phone model, memory, chosen settings, the steps of choosing the disc, memory every 30 seconds while playing, and the call stack of a crash. Passing `--title.game_root=…` on the command line skips the launcher.

On the first launch the game asks to create save data (choose **Yes**) and shows its online user agreement: open **View EULA** and **View Privacy Statement** once each, then **Agree**. Xbox Live features are not available.

**Icon.** The app's icon, title and launcher picture are original 3D renders in [ios-app/art](ios-app/art). To use another icon, place an asset catalog with an `AppIcon.appiconset` at `local/AppIcon.xcassets` before configuring, or pass `-DWWE2K17_APP_ICON_ASSETS=/path/to/AppIcon.xcassets`.

**Memory.** The [entitlements file](ios-app/App.entitlements) requests the [Increased Memory Limit](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.kernel.increased-memory-limit) entitlement. The test builds were signed with a wildcard development profile that does not grant it, and the game ran without it.

**System dialogs.** The app runs the runtime with `--kernel.headless=true`, so Xbox system dialogs (keyboard, message boxes) return their default answer instead of waiting on a window that touch and gamepad input cannot reach.

## Controls, HUD and settings

**Touch controls.** The landscape overlay has every Xbox control, arranged so that the game's button combinations need only two thumbs. The app's own text is in Thai: each button shows its Xbox letter, as in the game's prompts, and what it does in a match. The game's own text comes from the disc and is not translated.

| To do this | Touch |
| --- | --- |
| Run (LT + left stick) | Push the left stick past its rim; the knob turns orange. **LT** also works on its own |
| Reverse (RT) | The large button beside ABXY |
| Drag an opponent from a chain grapple (LT + RT + left stick) | Push the left stick past its rim and hold **RT** |
| Limb targeting (RB + ABXY) | Hold **RB** with the left thumb and tap with the right |
| Enter or leave the ring (LB + left stick) | Hold **LB** with the right thumb and push the stick towards the ropes |
| Taunt (D-pad) | Above the left stick |

Because running holds LT, pushing the stick past its rim also presses LT in menus.

Tap **แก้ไข** (Edit) to drag individual controls, then **เสร็จ** (Done) to play. While editing, the **โปร่งใส** (Transparency) slider at the top fades all the controls, up to 90%. Both are saved, and **รีเซ็ต** (Reset) restores the defaults. Positions saved with the earlier generic layout are not carried over. A connected controller hides the touch controls.

With two controllers the first one connected is player 1 and the second player 2. The touch controls are always player 1.

On a TV, joined by AirPlay (Screen Mirroring) or a cable, the game fills the TV and the phone keeps the controls and the settings ([external_screen.mm](ios-app/external_screen.mm)). The TV shows the game once it is started, not the launcher. Not tested on a TV yet.

[tests/touch_layout_test.cpp](tests/touch_layout_test.cpp) checks the default layout on a range of screen sizes and runs on any machine with a C++20 compiler; its first lines give the command.

**Picture quality.** The game draws at 720p. **ความละเอียดภาพ** in Settings shows that as it is, or enlarges it to 1080p or to the screen's own resolution with a sharp bicubic filter ([sharp_upscale.metal](metal-driver/sharp_upscale.metal)), in the pass that draws to the screen anyway. MetalFX is not offered: it took about 3.5 ms of a 23 ms frame on an iPhone 14 Pro Max, against about 1 ms. **ลบรอยหยัก (FXAA)** smooths edges in the 720p picture before that. **MSAA ของเกม** keeps the multisampling the game asks for, 4x in entrances and none to 4x in matches; the console's EDRAM holds such a picture only in parts, so the game draws the scene two or four times for it. Without it the game uses its own mode for a scene drawn once, or twice where a scene has extra steps ([game_fixes.cpp](game_fixes.cpp)); turning it back on waits for the next scene. **ความเข้มของเงา** makes the shadows on the ring and on the wrestlers' bodies lighter or darker, or turns them off, which also saves drawing them; **ขอบเงา** makes their edges softer or sharper. **ผู้ชมในสนาม** draws the whole crowd, half or a quarter of it, or none. **ความคมของภาพ** sets how sharp the enlarging filter is. **โทนภาพ** colors the picture in that same pass: ready-made tones, or sliders for brightness, contrast, saturation and warmth; the panel clears off the picture while a slider is held. **ลดภาพเองเมื่อเครื่องร้อน** simplifies the picture in steps while iOS reports the phone as hot: at most 1080p at once, then, if matches still run slow, no FXAA and a quarter of the crowd, then plain 720p; it goes back a step for each minute the phone is cooler ([heat_saver.h](ios-app/heat_saver.h)). All of these change at once; settings that wait for the next start of the game are marked ↻.

**Device settings.** On its first launch the app picks the picture settings for the iPhone model ([device_profile.h](ios-app/device_profile.h)): 720p without extras on A13 and A14 (iPhone 11 and 12), 1080p on A15 to A18, the screen's resolution on A19 and later, with FXAA everywhere and the game's own multisampling from A19 up. Phones with 4 GB of memory also keep fewer textures loaded. **ใช้ค่าแนะนำ** in the launcher's settings brings these back. The choices are estimates: only the iPhone Duo's speed has been measured.

**Blood.** The game draws blood only by chance, on moves that can cause it: 0 to 40% by the health left in the head, and 10% more for some attacks. **เลือดออก** in Settings multiplies that chance by 4 (the default) or 10, and makes any hit to the head draw blood once it is down to 30% or 64% of its health, and more at 0% or 30% ([game_fixes.cpp](game_fixes.cpp)). Women never bleed, as in the game. Blood also falls on the ring's mat, which the game itself does not draw: the driver paints it on the mat's texture ([mat_blood.h](metal-driver/mat_blood.h)) where the wrestler stands, until the next match. In the scene after a match the game shows only the last level of a wrestler's cuts, so the app shows the others there too. The game's own blood option has to be on. The log's "Blood:" lines show what the game went by at each such hit.

**Hair.** Strands of hair swing by values in each wrestler's file: drag, gravity, and a pull that straightens a strand, for a few speeds of the wrestler. **การพลิ้วของเส้นผม** in Settings makes gravity and the pull weaker together ([hair_swing.h](hair_swing.h)), so hair keeps its style at rest but follows the head later and settles more slowly. It covers whatever hangs from the head, so beards and masks too, but not clothes, and changes at once. In a simulation of the game's steps with the values of all wrestlers, hair took about 2 (**นุ่ม**, the default) and 3.5 (**นุ่มมาก**) times as long to come to rest.

**Added wrestlers.** The game reads its list of wrestlers from `chEtc.pac` at start, and then a save puts its own copy of the whole list in place. So a wrestler that a mod adds in an unused slot showed up only in a new game. Before a save's copy goes in, the slots that hold another wrestler than the game's files take the files' record ([roster_slots.h](roster_slots.h)). Without such a mod nothing changes.

**Body damage.** During a match a small figure for each wrestler in the upper corners of the screen ([body_status_view.mm](ios-app/body_status_view.mm)) shows how hurt the head, body, arms and legs are: blue above 64% of the health, yellow down to 30%, orange below that, and red with none left. A part blinks white three times when it is hit. The game keeps one value for both arms and one for both legs. **แสดงรูปความเจ็บของนักมวยปล้ำ** in Settings turns it off.

**Fit and Fill.** The switch keeps the original aspect ratio (**พอดี**) or stretches the image to the full display (**เต็มจอ**), which is where it starts.

**File mods.** Each folder in `Mods` in the app's folder is a mod whose files take the place of the game's, without changing **Game** ([mod_files.h](ios-app/mod_files.h)). A mod's file is matched to the game's by its path, with or without folders around it, or by its name alone where only one file of the game has it; case does not matter. A file put directly in `Mods` works too. At every start the app makes a folder of links to the game's files and the mods', which takes no space, and starts the game from there. The launcher's settings have a switch for each mod. Of two mods with the same file the later by name counts, and the log names what was replaced, left out or not recognised. `default.xex` cannot be replaced.

**Texture mods.** Pictures in `Mods/textures` in the app's folder replace the game's textures ([texture_mods.mm](metal-driver/texture_mods.mm)). With the environment variable `REX_METAL_DUMP` set to a folder, the driver writes each texture the game loads there as a PNG file whose name begins with the texture's hash; the app has no switch for it. A replacement is a PNG, JPG, TGA or DDS file (not BC7) of up to 4096x4096 whose name begins with the same 16 digits. Cube maps, volumes, render targets and textures the driver converts from rarer formats are left alone. The first time a picture shows as it is, while the app compresses it to ASTC 4x4 in the background ([packed_picture.cc](metal-driver/packed_picture.cc)); that copy, a quarter of the size in memory, takes its place and is kept in the app's caches folder (2 GB at most) for the next time. A picture that would leave the game short of memory goes without its largest levels. Dumped textures are the game's own art: keep them private.

**Performance HUD.** The panel shows FPS and the average frame time, the app's memory footprint and the memory iOS still lets it use, battery level, the time of day and the iOS [thermal state](https://developer.apple.com/documentation/foundation/processinfo/thermalstate-swift.enum). GPU use is in the driver's log lines, see [Performance](#performance). A bolt over the battery shows that the phone is charging. The gear button opens the settings panel, whose first switch turns the HUD on and off; without it, the body figures on the left take its place in the corner. The FPS figure covers half a second, so a single long frame shows as a brief drop to a few FPS.

**Recorded Shaders (เชเดอร์ที่บันทึกไว้).** The settings panel shows how many shaders and pipelines the phone has recorded. **แชร์** (Share) sends a copy through the iOS share sheet (AirDrop, Messages, Mail, Files). **นำเข้า** (Import) takes store files someone else shared and adds what is new the next time the game starts, behind the **กำลังเตรียมเชเดอร์** (Preparing shaders) screen. Files recorded for another game or by another version of the app are refused.

**Background shader compilation (สร้างเชเดอร์เบื้องหลัง).** This switch in the settings panel decides what happens to a shader the bundled store does not hold. Off, the default, compiles it before its first draw, which pauses that frame. On compiles it in the background, which can reduce pauses in new areas, though some draws still wait and effects can briefly be missing or look wrong. It takes effect after the game is fully closed and opened again. The stored shaders are built at launch either way.

## Performance

Measured on an iPhone Duo with the direct Metal driver. The driver writes one line to `Documents/logs` for every 300 frames the game presents, which is a 5-second window at 60 FPS, with the frame rate, the longest frame, the share of time the GPU was busy, the busiest threads and the phone's thermal state. The figures below come from those lines.

With each of those lines the driver also times every GPU pass of one frame with the GPU's own timestamps ([pass_timing.mm](metal-driver/pass_timing.mm)). It writes how much of the frame went to drawing, to compute and copies, and to nothing, then the costliest kinds of pass: vertex (or compute) and fragment time, how many there were, the function that started them, and a render pass's size, samples and formats.

When no frame comes for 90 ms, and again at 200 ms, the log says what every thread was at ([stall_trace.mm](metal-driver/stall_trace.mm)), at most once in 4 seconds.

**iPhone 14 Pro Max, 19 minutes in all, 12 of them a match.** The menus ran at 60.0 FPS with the GPU 9–34% busy. The match ran at 37–55 FPS with the GPU 84–97% busy at thermal state 2, so on this phone the GPU sets the speed. With no shader store in the app, the first match load had pauses of up to 1.7 s while shaders were compiled. The app stayed under 2 GB and did not crash.

**First launch after a clean install, about 5.5 minutes** (title, menus, one One on One match). The phone was at thermal state 0 and reached 1 for the last 7 windows. The app carried a store of 190 shaders and 454 pipelines recorded on macOS.

| Measure | Result |
| --- | --- |
| Windows | 65 |
| Title and menus | 19 windows: 16 at 59.8–60.1 FPS, 3 at 59.1–59.7 with a longest frame of 39–102 ms; the GPU 3–11% busy |
| Match load | 4 windows at 50.3–59.0 FPS with frames up to 117 ms |
| Match | 42 windows, about 3.5 minutes: 38 at 59.8–60.0 FPS with the longest frame 20–33 ms, 4 at 58.9–59.6 with single frames of 50–64 ms; mean 59.9 FPS |
| GPU in the match | 43–91% busy; 80–91% once the match was under way |
| Longest frame in the session | 117 ms, during the match load |
| Thread load in the match | the renderer's command thread 23–44% of a core, the game's busiest thread 23–28% |

The session recorded 1 shader and 17 pipelines that the store did not hold. They have since been added to the store, which now holds 191 shaders and 471 pipelines.

**Launch.** On the first launch after a clean install, the app copied 190 shaders and 454 pipelines into its cache in 3 ms and built them in 2.6 s. The second launch, with the merged store, built 471 pipelines in 120 ms, and the intro ran at 60 FPS.

**macOS.** On an Apple M5 Max, with other games running on the same Mac, from a cold shader cache: menus at 60.0 FPS with the GPU 1–4% busy, entrances at 30.0 FPS (the game's cinematic rate), and matches at 59.2–60.0 FPS with the GPU at most 32% busy. In a Hell in a Cell match after the fix described below, 15 consecutive windows were at 60.0 FPS.

## Technical notes

### Recompilation

ReXGlue 0.13.1 generated 594 C++ files holding 79,110 functions from the verified `default.xex`, with no unresolved branches. The [manifest](wwe2k17_manifest.toml) maps the C runtime's `setjmp` (`0x831B8040`) and `longjmp` (`0x831B7D20`) so that ReXGlue emits real non-local jumps. Both were found before the first run by their register save and restore (`std r13,152(r3)`, `ld r13,152(r7)`).

The local [registration template](templates/codegen/register_cpp.inja) walks the existing function mapping table instead of emitting one call per function, which keeps that unit quick to compile.

### Waiting for the GPU

The game ran from the first build, but one of its threads used 86–97% of a core in the menus and matches on macOS. The Xbox Direct3D library waits for the GPU in loops that call a check (`sub_82B80C30`) which pauses for about 2,000 cycles with `db16cyc` instructions before testing again. That pause translates to nothing, so the wait became a spin. Most of the waiting is frame pacing: the game fills its command ring and waits about 16 ms per frame for the GPU, which the console paced by its display refresh.

[game_fixes.cpp](game_fixes.cpp) wraps the check. While it says "keep waiting", the thread yields during the first millisecond of a wait, so short waits still end as soon as the GPU catches up, and sleeps 0.1 ms per check after that. A wait is recognised by its wait record and the start time the game stored in it. Measured on macOS over the same route and inputs, the thread fell from 91% to 9% of a core in the menus and from 79–82% (with a plain yield) to 13% in a match, at 60.0 FPS.

### Memory

At boot and at each match load the runtime logs bursts of failed allocations (`PhysicalHeap::AllocRange unable to alloc physical memory`). The game sizes its pools by asking for large blocks and halving the request until one fits. Every load completed, so the runtime's default title memory limit, which matches the console's, is kept. Those lines were 90% of a log, so patch 0018 moves them to the debug level.

### Shader compilation

XeniOS compiles new shaders on background threads by default and meanwhile skips the draw or draws without the pixel shader, which shows as black flashes or wrong colours the first time something appears. With the **สร้างเชเดอร์เบื้องหลัง** (Background shader compilation) switch off, as it is by default, the app sets `--async_shader_compilation=false` ([renderer_options.h](renderer_options.h)), so each new shader is compiled before its first draw instead.

The app also sets `--metal_prebuild_stored_pipelines=true`, an option of this project's [driver](metal-driver/metal_driver.mm). At launch the driver builds every pipeline in the stored cache on its compile threads before the game starts, and the app shows a **กำลังเตรียมเชเดอร์** (Preparing shaders) screen with a progress bar. Compilation then returns to the synchronous mode for anything new.

The stored cache grows as the game is played. It lives in Application Support, because iOS empties the caches folder when it wants the space. [shader_store_seed.h](ios-app/shader_store_seed.h) adds the shaders and pipelines bundled in the app to the cache on each launch, keeping what the device recorded itself, and [tools/merge_shader_store.py](tools/merge_shader_store.py) merges recordings from several devices into one store. It takes folders or the files players send from **เชเดอร์ที่บันทึกไว้** (Recorded Shaders), recognising each file by its header and the title ID its name starts with. Imports in the app are staged and added at the next launch, because the driver appends to the store files while the game runs. The driver records pipelines per graphics API, so recordings from Vulkan or Direct3D emulators cannot be used.

### Recording a frame

A drawing fault cannot be explained from a screenshot. In the game's settings, **เก็บข้อมูลเฟรมภาพ** (Record a frame) saves everything the GPU was given for one frame, with the finished picture, as a zip for the share sheet ([frame_capture.mm](ios-app/frame_capture.mm)). XeniOS's trace tools can replay it on another machine. The file holds the game's textures and models, so keep it private.

### Audio

The [iOS audio driver](ios-app/remoteio.mm) feeds a stereo RemoteIO device from a ring buffer kept about 32 ms full. A mixer thread at the user-interactive scheduling class asks ReXGlue for one 256-sample period every 5.33 ms, matching the Xbox audio frame interval, and makes up periods it missed after a late wake-up. The device callback only copies what is there.

### Runtime patches

| Patch | Purpose |
| --- | --- |
| [0001](runtime-patches/0001-darwin-vm-region.patch) | Memory region queries on Darwin |
| [0002](runtime-patches/0002-ios-runtime-build.patch) | Build the runtime libraries for iPhoneOS |
| [0003](runtime-patches/0003-ios-metal-presentation.patch) | Present through the UIKit window's Metal layer |
| [0004](runtime-patches/0004-ios-guest-memory.patch) | Guest memory backing on iOS |
| [0005](runtime-patches/0005-stream-large-disc-images.patch) | Read large disc images in chunks when a whole-file mapping fails |
| [0006](runtime-patches/0006-ios-gpu-timing.patch) | GPU timing for the HUD |
| [0007](runtime-patches/0007-sdl-display-pixel-density.patch) | Selectable output pixel density |
| [0008](runtime-patches/0008-integer-resolve-destinations.patch) | Correct integer-format render-target copies |
| [0009](runtime-patches/0009-readback-size-limit.patch) | `gpu.xenos.readback_resolve_max_kb` |
| [0010](runtime-patches/0010-idle-yield-sleep.patch) | Idle workers sleep instead of spinning |
| [0011](runtime-patches/0011-guest-memory-uploads-at-submission-start.patch) | `gpu.vulkan.upload_guest_memory_at_submission_start` |
| [0012](runtime-patches/0012-pause-gpu-while-inactive.patch) | Stop GPU work while the app is not active |
| [0013](runtime-patches/0013-resolve-to-texture.patch) | `gpu.xenos.resolve_to_texture` |
| [0014](runtime-patches/0014-no-placeholder-pipelines.patch) | No render-thread stalls for shader compilation |
| [0015](runtime-patches/0015-reset-gpu-ring-on-initialization.patch) | Reset both GPU ring positions when a ring is initialized again |
| [0016](runtime-patches/0016-memexport-readback-changed-words.patch) | Copy back only the words a shader export changed |
| [0017](runtime-patches/0017-stream-large-packages.patch) | Read large STFS packages in chunks when a whole-file mapping fails |
| [0018](runtime-patches/0018-quiet-allocation-probes.patch) | Failed allocation probes logged at the debug level |
| [0020](runtime-patches/0020-ios-input-without-waiting.patch) | Read the pads without waiting for the main thread on iOS |
| [0021](runtime-patches/0021-second-pad.patch) | Keep the touch controls on player 1, and let the only pad left play as player 1 |

The patches are shared with the other ports they were written for. 0007 to 0016 affect the Vulkan fallback driver only.

## Repository layout

| Path | Contents |
| --- | --- |
| [stage.py](stage.py), [tools/](tools) | Disc verification and staging, shader store merging |
| [wwe2k17_manifest.toml](wwe2k17_manifest.toml), [disc-manifest.json](disc-manifest.json) | Recompilation manifest and pinned disc hash |
| [game_fixes.cpp](game_fixes.cpp) | The GPU-wait hook, shared by both hosts |
| [renderer_options.h](renderer_options.h) | Renderer options, shared by both hosts |
| [templates/](templates) | Code generation template |
| [ios-cpu/](ios-cpu) | Build of the recompiled executable |
| [ios-app/](ios-app) | App shell: entry point, touch overlay, settings, audio driver, shader store seeding and sharing |
| [tests/](tests) | Checks of the touch layout, disc check and device settings |
| [mac-app/](mac-app) | Windowed macOS host for testing, with the scripted gamepad |
| [metal-driver/](metal-driver) | Direct Metal graphics driver built on the XeniOS renderer |
| [runtime-patches/](runtime-patches) | Patches for the ReXGlue 0.13.1 runtime |
| [third-party/](third-party) | Upstream license notices |
| `local/` | Your private build outputs, ignored by git |

## License

The ReXGlue-derived patches and code generation template retain the [upstream license notice](third-party/ReXGlue-LICENSE). The Metal driver's stand-in headers mirror interfaces from XeniOS and Xenia, whose [license notice](third-party/XeniOS-LICENSE) is included. The anti-aliasing is NVIDIA's FXAA 3.11 under [its own license](third-party/FXAA-LICENSE). The mods' pictures are compressed with Arm's astc-encoder, under the [Apache License 2.0](third-party/astc-encoder-LICENSE).

WWE 2K17 and the WWE names and likenesses are the property of their respective owners. This project is not affiliated with or endorsed by them, ships none of their code or assets, and requires a disc you own.
