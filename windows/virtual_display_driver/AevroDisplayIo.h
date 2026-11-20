#pragma once

#include <guiddef.h>
#include <winioctl.h>

inline constexpr GUID kAeduxDisplayInterface = {
    0xed79e5a6, 0x200b, 0x481c, {0xb5, 0x01, 0x77, 0xf1, 0x51, 0x7b, 0x3f, 0x12}};
inline constexpr unsigned long kAeduxAttachDisplay =
    CTL_CODE(FILE_DEVICE_UNKNOWN, 0x800, METHOD_BUFFERED, FILE_WRITE_ACCESS);
