cmake_minimum_required(VERSION 3.25)

project(wwe2k17_ios LANGUAGES CXX OBJCXX)
add_subdirectory(../ios-cpu ios-cpu)

set(REXGLUE_IOS_SOURCE "" CACHE PATH "Patched ReXGlue 0.13.1 source tree")
set(REXGLUE_IOS_LIB_DIR "${REXGLUE_IOS_SOURCE}/out/ios-arm64"
    CACHE PATH "Directory containing the Release iOS runtime libraries")
set(WWE2K17_BUNDLE_IDENTIFIER "org.wwe2k17recomp.ios"
    CACHE STRING "Bundle identifier for the local WWE 2K17 build")

set(WWE2K17_APP_ICON_ASSETS "${CMAKE_CURRENT_SOURCE_DIR}/../local/AppIcon.xcassets"
    CACHE PATH "Optional local asset catalog containing AppIcon, used instead of the app's own")
if (NOT IS_DIRECTORY "${WWE2K17_APP_ICON_ASSETS}/AppIcon.appiconset")
  set(WWE2K17_APP_ICON_ASSETS "${CMAKE_CURRENT_SOURCE_DIR}/art/AppIcon.xcassets")
endif ()
if (IS_DIRECTORY "${WWE2K17_APP_ICON_ASSETS}/AppIcon.appiconset")
  set(wwe2k17_icon_info [=[
    <key>CFBundleIcons</key>
    <dict>
        <key>CFBundlePrimaryIcon</key>
        <dict>
            <key>CFBundleIconName</key>
            <string>AppIcon</string>
            <key>CFBundleIconFiles</key>
            <array><string>AppIcon60x60</string></array>
        </dict>
    </dict>
    <key>CFBundleIcons~ipad</key>
    <dict>
        <key>CFBundlePrimaryIcon</key>
        <dict>
            <key>CFBundleIconName</key>
            <string>AppIcon</string>
            <key>CFBundleIconFiles</key>
            <array><string>AppIcon60x60</string><string>AppIcon76x76</string></array>
        </dict>
    </dict>
]=])
endif()

if (NOT EXISTS "${REXGLUE_IOS_SOURCE}/thirdparty/sdl3/include/SDL3/SDL_main.h")
  message(FATAL_ERROR "Set REXGLUE_IOS_SOURCE to the patched ReXGlue checkout with submodules")
endif ()

add_executable(wwe2k17 MACOSX_BUNDLE main.mm game_overlay.mm performance_hud.mm body_status_view.mm game_settings.mm guest_hooks.mm
  launcher.mm app_log.mm device_status.mm reports.mm
  report_sheet.mm support_sheet.mm memory_sheet.mm frame_capture.mm mods.mm shader_store_sharing.mm external_screen.mm ../game_fixes.cpp)
set_target_properties(wwe2k17 PROPERTIES
  CXX_STANDARD 23 CXX_STANDARD_REQUIRED ON CXX_EXTENSIONS OFF
  MACOSX_BUNDLE_INFO_PLIST "${CMAKE_CURRENT_SOURCE_DIR}/Info.plist.in"
  MACOSX_BUNDLE_GUI_IDENTIFIER "${WWE2K17_BUNDLE_IDENTIFIER}"
  OBJCXX_STANDARD 23 OBJCXX_STANDARD_REQUIRED ON OBJCXX_EXTENSIONS OFF
  XCODE_ATTRIBUTE_CODE_SIGN_ENTITLEMENTS "${CMAKE_CURRENT_SOURCE_DIR}/App.entitlements"
  BUILD_WITH_INSTALL_RPATH ON INSTALL_RPATH "@executable_path/Frameworks")
target_include_directories(wwe2k17 PRIVATE
  "${REXGLUE_IOS_SOURCE}/include" "${REXGLUE_SDK}/include" "${WWE2K17_GENERATED_DIR}"
  "${CMAKE_CURRENT_SOURCE_DIR}/.."
  "${REXGLUE_IOS_SOURCE}/thirdparty/sdl3/include")
target_compile_definitions(wwe2k17 PRIVATE REX_PHYSICAL_OFFSET_IN_CODE=1)
target_compile_options(wwe2k17 PRIVATE -fexperimental-library -fno-char8_t -fobjc-arc)
target_link_libraries(wwe2k17 PRIVATE wwe2k17_ios_cpu
  "-framework Foundation" "-framework UIKit" "-framework CoreGraphics"
  "-framework QuartzCore" "-framework UniformTypeIdentifiers" "-framework GameController"
  "-framework PhotosUI" z)

set(linked_libraries rexbase rexppc rexapp rexkernel rexxam rexxbdm SDL3.0 rexgpu-xenos-vulkan)
set(runtime_modules rexfilesystem rexhid rexapu rexui rexgpu rexapu-sdl3
    rexhid-sdl3 rexui-sdl3)
set(bundled_libraries)
foreach (name IN LISTS linked_libraries runtime_modules)
  set(library "${REXGLUE_IOS_LIB_DIR}/lib${name}.dylib")
  if (NOT EXISTS "${library}")
    message(FATAL_ERROR "Missing iOS runtime library ${library}")
  endif ()
  list(APPEND bundled_libraries "${library}")
  if (name IN_LIST linked_libraries)
    target_link_libraries(wwe2k17 PRIVATE "${library}")
  endif ()
endforeach ()

add_library(wwe2k17_remoteio SHARED remoteio.mm)
set_target_properties(wwe2k17_remoteio PROPERTIES
  OUTPUT_NAME rexapu-remoteio
  BUILD_WITH_INSTALL_RPATH ON INSTALL_RPATH "@loader_path"
  OBJCXX_STANDARD 23 OBJCXX_STANDARD_REQUIRED ON OBJCXX_EXTENSIONS OFF)
target_include_directories(wwe2k17_remoteio PRIVATE "${REXGLUE_SDK}/include")
target_compile_options(wwe2k17_remoteio PRIVATE -fexperimental-library -fno-char8_t -fobjc-arc)
target_link_libraries(wwe2k17_remoteio PRIVATE
  "${REXGLUE_IOS_LIB_DIR}/librexbase.dylib" objc
  "-framework Foundation" "-framework AVFoundation" "-framework AudioToolbox")
add_dependencies(wwe2k17 wwe2k17_remoteio)

set(WWE2K17_METAL_DRIVER "" CACHE FILEPATH "librexgpu-xenos-metal.dylib built by metal-driver/build-ios.sh")
if (WWE2K17_METAL_DRIVER)
  if (NOT EXISTS "${WWE2K17_METAL_DRIVER}")
    message(FATAL_ERROR "Missing Metal driver ${WWE2K17_METAL_DRIVER}")
  endif ()
  list(APPEND bundled_libraries "${WWE2K17_METAL_DRIVER}")
endif ()
list(APPEND bundled_libraries "$<TARGET_FILE:wwe2k17_remoteio>")

set_property(TARGET wwe2k17 APPEND PROPERTY LINK_DEPENDS "${bundled_libraries}")
add_custom_command(TARGET wwe2k17 POST_BUILD
  COMMAND ${CMAKE_COMMAND} -E make_directory "$<TARGET_BUNDLE_DIR:wwe2k17>/Frameworks"
  COMMAND ${CMAKE_COMMAND} -E copy_if_different ${bundled_libraries}
          "$<TARGET_BUNDLE_DIR:wwe2k17>/Frameworks"
  VERBATIM)

set(launcher_art
  "${CMAKE_CURRENT_SOURCE_DIR}/art/launcher-arena.jpg"
  "${CMAKE_CURRENT_SOURCE_DIR}/art/launcher-title.png")
set_property(TARGET wwe2k17 APPEND PROPERTY LINK_DEPENDS "${launcher_art}")
add_custom_command(TARGET wwe2k17 POST_BUILD
  COMMAND ${CMAKE_COMMAND} -E copy_if_different ${launcher_art} "$<TARGET_BUNDLE_DIR:wwe2k17>"
  VERBATIM)

# The shader store recorded while playing (local/shader-store, made with
# tools/merge_shader_store.py), shipped in the app and installed at launch by shader_store_seed.h.
# It holds game microcode, so it stays in the private local folder.
set(WWE2K17_SHADER_STORE "${CMAKE_CURRENT_SOURCE_DIR}/../local/shader-store"
    CACHE PATH "Optional folder of recorded shader store files to ship in the app")
file(GLOB store_files CONFIGURE_DEPENDS "${WWE2K17_SHADER_STORE}/*.xsh" "${WWE2K17_SHADER_STORE}/*.xpso")
if (store_files)
  set_property(TARGET wwe2k17 APPEND PROPERTY LINK_DEPENDS "${store_files}")
  add_custom_command(TARGET wwe2k17 POST_BUILD
    COMMAND ${CMAKE_COMMAND} -E make_directory "$<TARGET_BUNDLE_DIR:wwe2k17>/shader-store"
    COMMAND ${CMAKE_COMMAND} -E copy_if_different ${store_files}
            "$<TARGET_BUNDLE_DIR:wwe2k17>/shader-store"
    VERBATIM)
endif ()

if (wwe2k17_icon_info)
  file(GLOB_RECURSE icon_files CONFIGURE_DEPENDS "${WWE2K17_APP_ICON_ASSETS}/*")
  set_property(TARGET wwe2k17 APPEND PROPERTY LINK_DEPENDS "${icon_files}")
  add_custom_command(TARGET wwe2k17 POST_BUILD
    COMMAND xcrun actool --compile "$<TARGET_BUNDLE_DIR:wwe2k17>"
            --platform iphoneos --minimum-deployment-target "${CMAKE_OSX_DEPLOYMENT_TARGET}"
            --target-device iphone --target-device ipad --app-icon AppIcon
            --output-partial-info-plist "${CMAKE_CURRENT_BINARY_DIR}/AppIcon-info.plist"
            "${WWE2K17_APP_ICON_ASSETS}"
    VERBATIM)
endif()
