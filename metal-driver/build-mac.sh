#!/bin/sh
# Builds librexgpu-xenos-metal.dylib for macOS from the XeniOS graphics sources and this driver.
#   XENIOS_SOURCE   XeniOS source tree
#   XENIOS_BUILD    XeniOS macOS build tree (Ninja, Release, LTO off)
#   REXGLUE_SDK     ReXGlue 0.13.1 macOS SDK            (default local/rexglue-sdk)
#   REXGLUE_SOURCE  patched ReXGlue 0.13.1 source tree  (default local/rexglue-source)
#   ASTCENC_SOURCE  astc-encoder 5.7.1 source tree      (default: fetched)
# The library lands in local/xenios-gpu/.
set -e
D=$(cd "$(dirname "$0")" && pwd); L=$(dirname "$D")
XS=${XENIOS_SOURCE:?set XENIOS_SOURCE to the XeniOS source tree}
XB=${XENIOS_BUILD:?set XENIOS_BUILD to the XeniOS macOS build tree}
SDK=${REXGLUE_SDK:-$L/local/rexglue-sdk}; RS=${REXGLUE_SOURCE:-$L/local/rexglue-source}
G=$L/local/xenios-gpu; OBJ=$G/mac-objs; LIB=$XB/obj/macOS
mkdir -p "$OBJ"
python3 $D/recompile.py $XB $D/shim $OBJ | tail -3
FLAGS=$(python3 $D/flags.py $XB xenia-gpu ucode.cc)
cd $XB
eval /usr/bin/c++ -I$D/shim $FLAGS -c $D/shim/host_shim.cc -o $OBJ/host_shim.o
/usr/bin/cc -arch arm64 -O2 -I$XS/third_party -I$XS/third_party/stb -c $D/shim/stb_image_write.c -o $OBJ/stb_image_write.o
eval /usr/bin/c++ -x objective-c++ -I$D/shim $FLAGS -std=gnu++23 -I$RS/include -I$SDK/include -Wno-error -c $D/metal_driver.mm -o $OBJ/metal_driver.o
eval /usr/bin/c++ -x objective-c++ $FLAGS -std=gnu++23 -I$D -I$SDK/include -Wno-error -c $D/imgui_overlay.mm -o $OBJ/imgui_overlay.o
# FXAA and sharp upscaling: the shaders, and XeniOS's presenter with the places that use them. The object replaces the
# presenter in libxenia-ui-metal.a.
xcrun -sdk macosx metal -mmacosx-version-min=15.0 -I$XS/third_party/fxaa $D/fxaa.metal -o $OBJ/fxaa_metallib
xcrun -sdk macosx metal -mmacosx-version-min=15.0 $D/sharp_upscale.metal -o $OBJ/sharp_upscale_metallib
(cd $OBJ && xxd -i fxaa_metallib fxaa_metallib.h && xxd -i sharp_upscale_metallib sharp_upscale_metallib.h)
patch -s -o $OBJ/metal_presenter.mm $XS/src/xenia/ui/metal/metal_presenter.mm $D/presenter.patch
PRESENTER_FLAGS=$(python3 $D/flags.py $XB xenia-ui-metal metal_presenter.mm)
eval /usr/bin/c++ $PRESENTER_FLAGS -I$D -c $OBJ/metal_presenter.mm -o $OBJ/metal_presenter.o
eval /usr/bin/c++ -x objective-c++ -fblocks -I$D/shim $FLAGS -I$OBJ -Wno-error -c $D/fxaa.mm -o $OBJ/fxaa.o
eval /usr/bin/c++ -x objective-c++ -fblocks -I$D/shim $FLAGS -I$OBJ -Wno-error -c $D/sharp_upscale.mm -o $OBJ/sharp_upscale.o
# Timing of the GPU passes.
eval /usr/bin/c++ -x objective-c++ -fblocks -I$D/shim $FLAGS -std=gnu++23 -I$SDK/include -Wno-error -c $D/pass_timing.mm -o $OBJ/pass_timing.o
# What the threads were at in a long stall.
eval /usr/bin/c++ -x objective-c++ -fblocks -I$D/shim $FLAGS -std=gnu++23 -I$SDK/include -Wno-error -c $D/stall_trace.mm -o $OBJ/stall_trace.o
# The player's own pictures in place of the game's textures.
eval /usr/bin/c++ -x objective-c++ -fblocks -I$D/shim $FLAGS -std=gnu++23 -I$SDK/include -I$XS/third_party -Wno-error -c $D/texture_mods.mm -o $OBJ/texture_mods.o
# Compressing those pictures, with astc-encoder.
# The commit of astc-encoder 5.7.1, unless ASTCENC_SOURCE names a source tree.
AS=${ASTCENC_SOURCE:-$G/astc-encoder}
if [ ! -d "$AS" ]; then
  git init --quiet "$AS"
  git -C "$AS" fetch --quiet --depth 1 https://github.com/ARM-software/astc-encoder 0affb51aaf0e0de3a8b038fa32487d59754a1eed
  git -C "$AS" checkout --quiet FETCH_HEAD
fi
AS=$AS/Source
ASTC_FLAGS="-arch arm64 -mmacosx-version-min=15.0 -std=c++20 -O3 -ffp-contract=off -fno-math-errno -DNDEBUG -DASTCENC_NEON=1 -DASTCENC_SVE=0 -DASTCENC_SSE=0 -DASTCENC_AVX=0 -DASTCENC_POPCNT=0 -DASTCENC_F16C=0"
for f in $AS/astcenc_*.cpp $D/packed_picture.cc; do
  /usr/bin/c++ $ASTC_FLAGS -I$AS -c $f -o $OBJ/$(basename $f).o
done
# Where the memory goes.
eval /usr/bin/c++ -x objective-c++ -fblocks -I$D/shim $FLAGS -std=gnu++23 -I$SDK/include -Wno-error -c $D/memory_use.mm -o $OBJ/memory_use.o
# XeniOS sources that call these. The objects replace those recompile.py made of the same sources.
GPU_FLAGS=$(python3 $D/flags.py $XB xenia-gpu-metal metal_command_processor.cc)
for f in command_processor:command-processor texture_cache:texture-cache heap_pool:heap-pool argument_binder:argument-binder; do
  source=metal_${f%%:*}.cc
  patch -s -o $OBJ/$source $XS/src/xenia/gpu/metal/$source $D/${f##*:}.patch
  eval /usr/bin/c++ -I$D/shim $GPU_FLAGS -I$D -c $OBJ/$source -o $OBJ/xenia-gpu-metal__$source.o
done
patch -s -o $OBJ/render_target_cache.cc $XS/src/xenia/gpu/render_target_cache.cc $D/render-target-cache.patch
eval /usr/bin/c++ -I$D/shim $FLAGS -I$D -c $OBJ/render_target_cache.cc -o $OBJ/xenia-gpu__render_target_cache.cc.o
/usr/bin/c++ -dynamiclib -arch arm64 -mmacosx-version-min=15.0 -install_name @rpath/librexgpu-xenos-metal.dylib \
  -o $G/librexgpu-xenos-metal.dylib $OBJ/*.o \
  $LIB/libxenia-ui-metal.a $LIB/libxenia-ui.a $LIB/libxenia-base.a $LIB/libspirv2air.a $LIB/libairbc.a $LIB/libmtlb.a \
  $LIB/libglslang-spirv.a $LIB/libfmt.a $LIB/libsnappy.a $LIB/libxxhash.a $LIB/libzlib-ng.a \
  $SDK/lib/librexbase.dylib $SDK/lib/librexgpu.dylib \
  -framework Foundation -framework Metal -framework MetalKit -framework MetalFX -framework QuartzCore \
  -framework AppKit -framework IOKit -framework CoreFoundation -framework CoreGraphics
echo built $G/librexgpu-xenos-metal.dylib
