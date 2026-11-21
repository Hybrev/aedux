#ifndef AEDUX_MIRROR_SIZE_H_
#define AEDUX_MIRROR_SIZE_H_

#include <stdint.h>

typedef struct {
  int width;
  int height;
} AeduxFrameSize;

static inline AeduxFrameSize AeduxMirrorSize(int width, int height) {
  if (width < 2 || height < 2) {
    const AeduxFrameSize empty = {0, 0};
    return empty;
  }
  const int max_width = width >= height ? 1920 : 1080;
  const int max_height = width >= height ? 1080 : 1920;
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
