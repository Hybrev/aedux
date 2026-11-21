#ifndef RUNNER_CAPTURE_PIXELS_H_
#define RUNNER_CAPTURE_PIXELS_H_

#include <stddef.h>
#include <stdint.h>
#include <vector>

#include "../../native/stream_size.h"

namespace aedux {
void ToI420(const uint8_t* data, size_t stride, int width, int height,
            std::vector<uint8_t>& i420);

class BgraScaler {
 public:
  void Configure(AeduxFrameSize output, bool reserve_pixels);
  const uint8_t* Scale(const uint8_t* source, size_t stride,
                       AeduxFrameSize input, AeduxFrameSize output);

 private:
  std::vector<size_t> source_columns_;
  std::vector<uint32_t> scaled_bgra_;
};
}  // namespace aedux

#endif
