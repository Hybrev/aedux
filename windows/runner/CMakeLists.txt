cmake_minimum_required(VERSION 3.14)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME} WIN32
  "display_bridge.cpp"
  "extend_setup.cpp"
  "virtual_display.cpp"
  "windows_capture.cpp"
  "capture_diagnostics.cpp"
  "capture_frames.cpp"
  "capture_pixels.cpp"
  "usb_adapters.cpp"
  "flutter_window.cpp"
  "main.cpp"
  "utils.cpp"
  "win32_window.cpp"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
  "Runner.rc"
  "runner.exe.manifest"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})
target_compile_features(${BINARY_NAME} PRIVATE cxx_std_20)

# Add preprocessor definitions for the build version.
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION=\"${FLUTTER_VERSION}\"")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MAJOR=${FLUTTER_VERSION_MAJOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MINOR=${FLUTTER_VERSION_MINOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_PATCH=${FLUTTER_VERSION_PATCH}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_BUILD=${FLUTTER_VERSION_BUILD}")

string(TOLOWER "$ENV{AEDUX_LAUNCHER_ICON}" AEDUX_LAUNCHER_ICON)
if(AEDUX_LAUNCHER_ICON STREQUAL "outlined")
  target_compile_definitions(${BINARY_NAME} PRIVATE AEDUX_ICON_OUTLINED)
elseif(AEDUX_LAUNCHER_ICON STREQUAL "transparent")
  target_compile_definitions(${BINARY_NAME} PRIVATE AEDUX_ICON_TRANSPARENT)
elseif(NOT AEDUX_LAUNCHER_ICON STREQUAL "" AND
       NOT AEDUX_LAUNCHER_ICON STREQUAL "default")
  message(FATAL_ERROR "Set AEDUX_LAUNCHER_ICON to default, outlined, or transparent.")
endif()

if(AEVRO_SIGNED_DRIVER_DIR)
  string(TOUPPER "${AEDUX_EXTEND_SIGNER_SHA256}" EXTEND_SIGNER_FINGERPRINT)
  target_compile_definitions(${BINARY_NAME} PRIVATE
    "AEDUX_EXTEND_SIGNER_SHA256=\"${EXTEND_SIGNER_FINGERPRINT}\"")
endif()

# Disable Windows macros that collide with C++ standard library functions.
target_compile_definitions(${BINARY_NAME} PRIVATE "NOMINMAX" "LIB_WEBRTC_API_DLL" "RTC_DESKTOP_DEVICE")

# Add dependency libraries and include directories. Add any application-specific
# dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter flutter_wrapper_app)
set(AEDUX_LIBWEBRTC "${FLUTTER_MANAGED_DIR}/ephemeral/.plugin_symlinks/flutter_webrtc/third_party/libwebrtc")
target_include_directories(${BINARY_NAME} PRIVATE "${AEDUX_LIBWEBRTC}/include")
target_link_libraries(${BINARY_NAME} PRIVATE
  "${AEDUX_LIBWEBRTC}/lib/libwebrtc.dll.lib"
  "iphlpapi.lib" "ws2_32.lib" "cfgmgr32.lib" "dwmapi.lib" "setupapi.lib" "d3d11.lib" "windowsapp.lib"
  "advapi32.lib" "crypt32.lib" "ole32.lib" "shell32.lib" "wintrust.lib")
target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")

# Run the Flutter tool portions of the build. This must not be removed.
add_dependencies(${BINARY_NAME} flutter_assemble)

find_program(AEDUX_GO_EXECUTABLE NAMES go)
if(NOT AEDUX_GO_EXECUTABLE)
  message(FATAL_ERROR "Install Go 1.23+ to build the Aedux USB relay.")
endif()
set(AEDUX_GO_ARCH amd64)
if(CMAKE_GENERATOR_PLATFORM MATCHES "^[Aa][Rr][Mm]64$" OR
   CMAKE_SYSTEM_PROCESSOR MATCHES "^[Aa][Rr][Mm]64$|^aarch64$")
  set(AEDUX_GO_ARCH arm64)
endif()
set(AEDUX_RELAY_SOURCE "${CMAKE_CURRENT_SOURCE_DIR}/../../native/usb_relay")
set(AEDUX_RELAY_BINARY "${CMAKE_CURRENT_BINARY_DIR}/aedux-usb-relay.exe")
file(GLOB AEDUX_RELAY_SOURCES CONFIGURE_DEPENDS "${AEDUX_RELAY_SOURCE}/*.go")
add_custom_command(
  OUTPUT "${AEDUX_RELAY_BINARY}"
  COMMAND ${CMAKE_COMMAND} -E env GOOS=windows GOARCH=${AEDUX_GO_ARCH} CGO_ENABLED=0
          "${AEDUX_GO_EXECUTABLE}" build -trimpath -buildvcs=false
          "-ldflags=-H=windowsgui" -o "${AEDUX_RELAY_BINARY}" .
  DEPENDS ${AEDUX_RELAY_SOURCES} "${AEDUX_RELAY_SOURCE}/go.mod" "${AEDUX_RELAY_SOURCE}/go.sum"
  WORKING_DIRECTORY "${AEDUX_RELAY_SOURCE}"
  VERBATIM)
add_custom_target(aedux_usb_relay ALL DEPENDS "${AEDUX_RELAY_BINARY}")
add_dependencies(${BINARY_NAME} aedux_usb_relay)
