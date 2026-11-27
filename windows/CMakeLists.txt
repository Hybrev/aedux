# Project-level configuration.
cmake_minimum_required(VERSION 3.15)
# Explicitly opt in to modern CMake behaviors before selecting the toolchain.
cmake_policy(VERSION 3.15...3.25)
project(aedux LANGUAGES CXX)

# The name of the executable created for the application. Change this to change
# the on-disk name of your application.
set(BINARY_NAME "aedux")

# Define build configuration option.
get_property(IS_MULTICONFIG GLOBAL PROPERTY GENERATOR_IS_MULTI_CONFIG)
if(IS_MULTICONFIG)
  set(CMAKE_CONFIGURATION_TYPES "Debug;Profile;Release"
    CACHE STRING "" FORCE)
else()
  if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
    set(CMAKE_BUILD_TYPE "Debug" CACHE
      STRING "Flutter build mode" FORCE)
    set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS
      "Debug" "Profile" "Release")
  endif()
endif()
# Define settings for the Profile build mode.
set(CMAKE_EXE_LINKER_FLAGS_PROFILE "${CMAKE_EXE_LINKER_FLAGS_RELEASE}")
set(CMAKE_SHARED_LINKER_FLAGS_PROFILE "${CMAKE_SHARED_LINKER_FLAGS_RELEASE}")
set(CMAKE_C_FLAGS_PROFILE "${CMAKE_C_FLAGS_RELEASE}")
set(CMAKE_CXX_FLAGS_PROFILE "${CMAKE_CXX_FLAGS_RELEASE}")

# Use Unicode for all projects.
add_definitions(-DUNICODE -D_UNICODE)

# Compilation settings that should be applied to most targets.
#
# Be cautious about adding new options here, as plugins use this function by
# default. In most cases, you should add new options to specific targets instead
# of modifying this function.
function(APPLY_STANDARD_SETTINGS TARGET)
  target_compile_features(${TARGET} PUBLIC cxx_std_17)
  target_compile_options(${TARGET} PRIVATE /W4 /WX /wd4100)
  target_compile_options(${TARGET} PRIVATE /EHsc)
  target_compile_definitions(${TARGET} PRIVATE "_HAS_EXCEPTIONS=0")
  target_compile_definitions(${TARGET} PRIVATE "$<$<CONFIG:Debug>:_DEBUG>")
endfunction()

# Flutter library and tool build rules.
set(FLUTTER_MANAGED_DIR "${CMAKE_CURRENT_SOURCE_DIR}/flutter")
add_subdirectory(${FLUTTER_MANAGED_DIR})

# Application build; see runner/CMakeLists.txt.
set(AEVRO_SIGNED_DRIVER_DIR "$ENV{AEVRO_SIGNED_DRIVER_DIR}")
set(AEDUX_EXTEND_SIGNER_SHA256 "$ENV{AEDUX_EXTEND_SIGNER_SHA256}")
if(AEVRO_SIGNED_DRIVER_DIR)
  string(LENGTH "${AEDUX_EXTEND_SIGNER_SHA256}" SIGNER_LENGTH)
  if(NOT SIGNER_LENGTH EQUAL 64 OR
     NOT AEDUX_EXTEND_SIGNER_SHA256 MATCHES "^[0-9A-Fa-f]+$")
    message(FATAL_ERROR "Set AEDUX_EXTEND_SIGNER_SHA256 to the helper signing certificate SHA-256 fingerprint.")
  endif()
endif()
add_subdirectory("runner")


# Generated plugin build rules, which manage building the plugins and adding
# them to the application.
include(flutter/generated_plugins.cmake)

if(AEVRO_SIGNED_DRIVER_DIR)
  file(TO_CMAKE_PATH "${AEVRO_SIGNED_DRIVER_DIR}" SIGNED_DRIVER_RESOURCE_DIR)
  foreach(DRIVER_FILE IN ITEMS IddSampleDriver.inf IddSampleDriver.cat IddSampleDriver.dll)
    if(NOT EXISTS "${SIGNED_DRIVER_RESOURCE_DIR}/${DRIVER_FILE}")
      message(FATAL_ERROR "Signed Aedux driver package is missing ${DRIVER_FILE}.")
    endif()
  endforeach()
  configure_file("virtual_display_driver/driver_package.rc.in" "driver_package.rc" @ONLY)
  add_executable(install_aedux_display WIN32
    "virtual_display_driver/install_driver.cpp" "${CMAKE_CURRENT_BINARY_DIR}/driver_package.rc")
  target_compile_definitions(install_aedux_display PRIVATE AEDUX_EMBEDDED_DRIVER)
  set_property(TARGET install_aedux_display PROPERTY
    MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")
  # Resolve the elevated helper's imports from System32.
  target_link_options(install_aedux_display PRIVATE "/DEPENDENTLOADFLAG:0x800")
  target_link_libraries(install_aedux_display PRIVATE "advapi32.lib" "ole32.lib")
else()
  add_executable(install_aedux_display "virtual_display_driver/install_driver.cpp")
endif()
apply_standard_settings(install_aedux_display)
target_link_libraries(install_aedux_display PRIVATE "newdev.lib" "setupapi.lib")



# === Installation ===
# Support files are copied into place next to the executable, so that it can
# run in place. This is done instead of making a separate bundle (as on Linux)
# so that building and running from within Visual Studio will work.
set(BUILD_BUNDLE_DIR "$<TARGET_FILE_DIR:${BINARY_NAME}>")
# Make the "install" step default, as it's required to run.
set(CMAKE_VS_INCLUDE_INSTALL_TO_DEFAULT_BUILD 1)
if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)
  set(CMAKE_INSTALL_PREFIX "${BUILD_BUNDLE_DIR}" CACHE PATH "..." FORCE)
endif()

set(INSTALL_BUNDLE_DATA_DIR "${CMAKE_INSTALL_PREFIX}/data")
set(INSTALL_BUNDLE_LIB_DIR "${CMAKE_INSTALL_PREFIX}")

install(TARGETS ${BINARY_NAME} install_aedux_display RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

install(FILES "${CMAKE_CURRENT_BINARY_DIR}/runner/aedux-usb-relay.exe"
  DESTINATION "${CMAKE_INSTALL_PREFIX}" COMPONENT Runtime)

install(FILES "${FLUTTER_ICU_DATA_FILE}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

if(PLUGIN_BUNDLED_LIBRARIES)
  install(FILES "${PLUGIN_BUNDLED_LIBRARIES}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()

# Copy the native assets provided by the hook/build.dart from all packages.
set(NATIVE_ASSETS_DIR "${PROJECT_BUILD_DIR}native_assets/windows/")
install(DIRECTORY "${NATIVE_ASSETS_DIR}"
   DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
   COMPONENT Runtime)

# Fully re-copy the assets directory on each build to avoid having stale files
# from a previous install.
set(FLUTTER_ASSET_DIR_NAME "flutter_assets")
install(CODE "
  file(REMOVE_RECURSE \"${INSTALL_BUNDLE_DATA_DIR}/${FLUTTER_ASSET_DIR_NAME}\")
  " COMPONENT Runtime)
install(DIRECTORY "${PROJECT_BUILD_DIR}/${FLUTTER_ASSET_DIR_NAME}"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}" COMPONENT Runtime)

# Install the AOT library on non-Debug builds only.
install(FILES "${AOT_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  CONFIGURATIONS Profile;Release
  COMPONENT Runtime)
