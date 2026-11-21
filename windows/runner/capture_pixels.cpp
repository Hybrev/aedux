#include "capture_pixels.h"

#include <cstring>

namespace aedux {
void ToI420(const uint8_t* data, size_t stride, int width, int height,
            std::vector<uint8_t>& i420) {
  const auto size = static_cast<size_t>(width) * static_cast<size_t>(height);
  i420.resize(size * 3 / 2);
  auto* y_plane = i420.data();
  auto* u_plane = y_plane + size;
  auto* v_plane = u_plane + size / 4;
  const auto luma = [](int b, int g, int r) {
    return static_cast<uint8_t>(((25 * b + 129 * g + 66 * r + 128) >> 8) + 16);
  };
  for (int row = 0; row < height; row += 2) {
    const auto* top = data + static_cast<size_t>(row) * stride;
    const auto* bottom = top + stride;
    auto* top_y = y_plane + static_cast<size_t>(row) * static_cast<size_t>(width);
    auto* bottom_y = top_y + width;
    for (int x = 0; x < width; x += 2, top += 8, bottom += 8) {
      top_y[x] = luma(top[0], top[1], top[2]);
      top_y[x + 1] = luma(top[4], top[5], top[6]);
      bottom_y[x] = luma(bottom[0], bottom[1], bottom[2]);
      bottom_y[x + 1] = luma(bottom[4], bottom[5], bottom[6]);
      const int b = (top[0] + top[4] + bottom[0] + bottom[4] + 2) / 4;
      const int g = (top[1] + top[5] + bottom[1] + bottom[5] + 2) / 4;
      const int r = (top[2] + top[6] + bottom[2] + bottom[6] + 2) / 4;
      *u_plane++ = static_cast<uint8_t>(((112 * b - 74 * g - 38 * r + 128) >> 8) + 128);
      *v_plane++ = static_cast<uint8_t>(((-18 * b - 94 * g + 112 * r + 128) >> 8) + 128);
    }
  }
}

void BgraScaler::Configure(AeduxFrameSize output, bool reserve_pixels) {
  if (reserve_pixels) {
    scaled_bgra_.reserve(static_cast<size_t>(output.width) * output.height);
    source_columns_.reserve(output.width);
  }
  source_columns_.clear();
}

const uint8_t* BgraScaler::Scale(const uint8_t* source, size_t stride,
                                 AeduxFrameSize input, AeduxFrameSize output) {
  const auto width = static_cast<size_t>(output.width);
  const auto height = static_cast<size_t>(output.height);
  scaled_bgra_.resize(width * height);
  if (source_columns_.empty()) {
    source_columns_.resize(width);
    for (size_t x = 0; x < width; ++x) {
      source_columns_[x] = ((2 * x + 1) * input.width / (2 * width)) * sizeof(uint32_t);
    }
  }
  for (size_t y = 0; y < height; ++y) {
    const auto* row = source + ((2 * y + 1) * input.height / (2 * height)) * stride;
    for (size_t x = 0; x < width; ++x) {
      std::memcpy(&scaled_bgra_[y * width + x], row + source_columns_[x], sizeof(uint32_t));
    }
  }
  return reinterpret_cast<const uint8_t*>(scaled_bgra_.data());
}
}  // namespace aedux
