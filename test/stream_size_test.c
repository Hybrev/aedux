#include <assert.h>

#include "../native/stream_size.h"

static void ExpectSize(int width, int height, int resolution,
                       int expected_width, int expected_height) {
  const AeduxFrameSize actual = AeduxStreamSize(width, height, resolution);
  assert(actual.width == expected_width);
  assert(actual.height == expected_height);
  assert(actual.width <= width && actual.height <= height);
}

int main(void) {
  assert(AeduxValidMonitorSize(320, 320));
  assert(AeduxValidMonitorSize(4096, 2160));
  assert(!AeduxValidMonitorSize(319, 1080));
  assert(!AeduxValidMonitorSize(4097, 1080));
  assert(!AeduxValidMonitorSize(4096, 2161));
  ExpectSize(3200, 1440, AEDUX_NATIVE_RESOLUTION, 3200, 1440);
  ExpectSize(3200, 1440, 1080, 1920, 864);
  ExpectSize(3200, 1440, 720, 1280, 576);
  ExpectSize(1440, 3200, 720, 576, 1280);
  ExpectSize(2556, 1179, AEDUX_NATIVE_RESOLUTION, 2556, 1178);
  ExpectSize(1179, 2556, AEDUX_NATIVE_RESOLUTION, 1178, 2556);
  ExpectSize(3840, 2160, 1080, 1920, 1080);
  ExpectSize(2160, 3840, 1080, 1080, 1920);
  ExpectSize(3440, 1440, 1080, 1920, 802);
  ExpectSize(2561, 1441, 1080, 1918, 1080);
  ExpectSize(1279, 719, 1080, 1278, 718);
  ExpectSize(960, 720, 1080, 960, 720);
  ExpectSize(1920, 1080, 1080, 1920, 1080);
  ExpectSize(3000, 3000, 1080, 1080, 1080);
  ExpectSize(1, 720, 1080, 0, 0);
  ExpectSize(1920, 1080, 720, 1280, 720);
  ExpectSize(1920, 1080, 540, 960, 540);
  ExpectSize(2160, 3840, 720, 720, 1280);
  ExpectSize(2160, 3840, 540, 540, 960);
  ExpectSize(3440, 1440, 720, 1280, 534);
  ExpectSize(3440, 1440, 540, 960, 400);
  ExpectSize(1279, 719, 720, 1278, 718);
  ExpectSize(640, 360, 540, 640, 360);
  ExpectSize(1920, 1080, 480, 0, 0);
}
