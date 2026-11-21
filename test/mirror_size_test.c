#include <assert.h>

#include "../native/mirror_size.h"

static void ExpectSize(int width, int height, int expected_width,
                       int expected_height) {
  const AeduxFrameSize actual = AeduxMirrorSize(width, height);
  assert(actual.width == expected_width);
  assert(actual.height == expected_height);
  assert(actual.width <= width && actual.height <= height);
}

int main(void) {
  ExpectSize(3840, 2160, 1920, 1080);
  ExpectSize(2160, 3840, 1080, 1920);
  ExpectSize(3440, 1440, 1920, 802);
  ExpectSize(2561, 1441, 1918, 1080);
  ExpectSize(1279, 719, 1278, 718);
  ExpectSize(960, 720, 960, 720);
  ExpectSize(1920, 1080, 1920, 1080);
  ExpectSize(3000, 3000, 1080, 1080);
  ExpectSize(1, 720, 0, 0);
}
