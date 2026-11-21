#ifndef AEDUX_STREAM_SIZE_H_
#define AEDUX_STREAM_SIZE_H_

#include <stdint.h>

typedef struct {
  int width;
  int height;
} AeduxFrameSize;

enum { AEDUX_NATIVE_RESOLUTION = 0 };

static inline int AeduxValidMonitorSize(int width, int height) {
  return width >= 320 && width <= 4096 && height >= 320 && height <= 4096 &&
         width * height <= 4096 * 2160;
}

static inline int AeduxValidResolution(int lines) {
  return lines == 1080 || lines == 720 || lines == 540;
}

static inline AeduxFrameSize AeduxStreamSize(int width, int height, int lines) {
  if (width < 2 || height < 2 || (lines != AEDUX_NATIVE_RESOLUTION && !AeduxValidResolution(lines))) {
    const AeduxFrameSize empty = {0, 0};
    return empty;
  }
  if (lines == AEDUX_NATIVE_RESOLUTION) {
    const AeduxFrameSize native = {width & ~1, height & ~1};
    return native;
  }
  const int long_edge = lines * 16 / 9;
  const int max_width = width >= height ? long_edge : lines;
  const int max_height = width >= height ? lines : long_edge;
  if (width > max_width || height > max_height) {
    if ((int64_t)width * max_height >= (int64_t)height * max_width) {
      height = (int)((int64_t)height * max_width / width);
      width = max_width;
    } else {
      width = (int)((int64_t)width * max_height / height);
      height = max_height;
    }
  }
  AeduxFrameSize size = {width < 2 ? 2 : width & ~1,
                         height < 2 ? 2 : height & ~1};
  return size;
}

#endif
