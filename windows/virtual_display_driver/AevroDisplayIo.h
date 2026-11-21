#pragma once

#include <cstdint>
#include <guiddef.h>
#include <winioctl.h>

inline constexpr GUID kAeduxDisplayInterface = {
    0xed79e5a6, 0x200b, 0x481c, {0xb5, 0x01, 0x77, 0xf1, 0x51, 0x7b, 0x3f, 0x12}};
inline constexpr unsigned long kAeduxAttachDisplay =
    CTL_CODE(FILE_DEVICE_UNKNOWN, 0x800, METHOD_BUFFERED, FILE_WRITE_ACCESS);

inline constexpr unsigned long kAeduxAttachSizedDisplay =
    CTL_CODE(FILE_DEVICE_UNKNOWN, 0x801, METHOD_BUFFERED, FILE_WRITE_ACCESS);
inline constexpr uint32_t kAeduxDisplayRequestVersion = 1;

struct AeduxDisplayRequest {
  uint32_t version;
  int32_t width;
  int32_t height;
};
static_assert(sizeof(AeduxDisplayRequest) == 12);
