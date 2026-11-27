#pragma once

#define AEDUX_DRIVER_INF_RESOURCE 101
#define AEDUX_DRIVER_CAT_RESOURCE 102
#define AEDUX_DRIVER_DLL_RESOURCE 103

#ifndef RC_INVOKED
inline constexpr wchar_t kAeduxSetupRegistryKey[] = L"SOFTWARE\\Aedux";
inline constexpr wchar_t kAeduxRestartMarker[] = L"ExtendRestartRequired";
#endif
