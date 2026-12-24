# SPDX-License-Identifier: AGPL-3.0-or-later
#
# KickEmulator: builds against a firmware ref fetched by URL and ref (cmake/KickemFirmware.cmake).
#
#   cmake -S . -B build [-DKICKEM_FIRMWARE_URL=<url>] [-DKICKEM_FIRMWARE_REF=<ref>]
#   cmake -S . -B build -DKICKEM_FIRMWARE_DIR=<local 0700-AAM checkout>
#
# On Windows add -G Ninja and run it in an "x64 Native Tools" prompt (kickem does both itself).
# On macOS export MACOSX_DEPLOYMENT_TARGET=12.0 first (the firmware's JUCE needs it).
cmake_minimum_required(VERSION 3.22)

project(KickEmulator VERSION 0.1.0 LANGUAGES C CXX)

if(MSVC)
    # The C++ runtime in the program itself: it then runs on Windows 10 without a redistributable.
    set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")
    add_compile_definitions(_CRT_SECURE_NO_WARNINGS)
    add_compile_options(/utf-8)
endif()

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_EXPORT_COMPILE_COMMANDS ON)

list(APPEND CMAKE_MODULE_PATH "${CMAKE_CURRENT_SOURCE_DIR}/cmake")
include(KickemFirmware)

add_subdirectory(tools/protocol_roundtrip)

# The panel (kickem-panel): a JUCE GUI program, so it needs -DKICKEM_PROTOCOL_JUCE=juce.
add_subdirectory(panel)
