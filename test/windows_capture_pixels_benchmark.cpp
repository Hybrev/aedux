#include "../windows/runner/capture_pixels.h"

#include <algorithm>
#include <array>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <string_view>

namespace {
class FusedConversion {
 public:
  FusedConversion(AeduxFrameSize input, AeduxFrameSize output, size_t stride)
      : output_(output), columns_(output.width), rows_(output.height) {
    for (size_t x = 0; x < columns_.size(); ++x) {
      columns_[x] = ((2 * x + 1) * input.width / (2 * columns_.size())) * 4;
    }
    for (size_t y = 0; y < rows_.size(); ++y) {
      rows_[y] = ((2 * y + 1) * input.height / (2 * rows_.size())) * stride;
    }
  }

  void Convert(const uint8_t* source, std::vector<uint8_t>& output) const {
    const auto width = static_cast<size_t>(output_.width);
    const auto area = width * output_.height;
    output.resize(area * 3 / 2);
    auto* y0 = output.data();
    auto* u = y0 + area;
    auto* v = u + area / 4;
    const auto luma = [](const uint8_t* pixel) {
      return static_cast<uint8_t>(
          ((25 * pixel[0] + 129 * pixel[1] + 66 * pixel[2] + 128) >> 8) + 16);
    };
    for (size_t y = 0; y < rows_.size(); y += 2, y0 += width * 2) {
      const auto* row0 = source + rows_[y];
      const auto* row1 = source + rows_[y + 1];
      auto* y1 = y0 + width;
      for (size_t x = 0; x < width; x += 2) {
        const size_t left = columns_[x];
        const size_t right = columns_[x + 1];
        const auto* tl = row0 + left;
        const auto* tr = row0 + right;
        const auto* bl = row1 + left;
        const auto* br = row1 + right;
        y0[x] = luma(tl);
        y0[x + 1] = luma(tr);
        y1[x] = luma(bl);
        y1[x + 1] = luma(br);
        const int b = (tl[0] + tr[0] + bl[0] + br[0] + 2) / 4;
        const int g = (tl[1] + tr[1] + bl[1] + br[1] + 2) / 4;
        const int r = (tl[2] + tr[2] + bl[2] + br[2] + 2) / 4;
        *u++ = static_cast<uint8_t>(((112 * b - 74 * g - 38 * r + 128) >> 8) + 128);
        *v++ = static_cast<uint8_t>(((-18 * b - 94 * g + 112 * r + 128) >> 8) + 128);
      }
    }
  }

 private:
  AeduxFrameSize output_;
  std::vector<size_t> columns_;
  std::vector<size_t> rows_;
};

std::vector<uint8_t> SamplePixels(AeduxFrameSize input, size_t stride) {
  std::vector<uint8_t> source(stride * input.height, 0xfe);
  uint32_t seed = 0xc0ffee;
  for (int y = 0; y < input.height; ++y) {
    auto* row = source.data() + y * stride;
    for (int x = 0; x < input.width * 4; ++x) {
      seed = seed * 1664525U + 1013904223U;
      row[x] = static_cast<uint8_t>(seed >> 24);
    }
  }
  return source;
}

template <typename Conversion>
double MedianFrameTime(Conversion conversion, const std::vector<uint8_t>& pixels) {
  using Clock = std::chrono::steady_clock;
  using Milliseconds = std::chrono::duration<double, std::milli>;
  std::array<double, 15> times{};
  unsigned int checksum = 0;
  for (size_t sample = 0; sample < times.size(); ++sample) {
    const auto start = Clock::now();
    conversion();
    times[sample] = Milliseconds(Clock::now() - start).count();
    checksum += pixels[(sample * 16381) % pixels.size()];
  }
  if (checksum == 0) std::abort();
  std::sort(times.begin(), times.end());
  return times[times.size() / 2];
}

void Check(AeduxFrameSize input, size_t stride, const std::vector<uint8_t>& source,
           int preset, bool benchmark) {
  const auto output = AeduxStreamSize(input.width, input.height, preset);
  aedux::BgraScaler scaler;
  const bool scaling = output.width != input.width || output.height != input.height;
  scaler.Configure(output, scaling);
  FusedConversion fused(input, output, stride);
  std::vector<uint8_t> reference;
  std::vector<uint8_t> candidate;
  const auto convertReference = [&] {
    const auto* data = scaling ? scaler.Scale(source.data(), stride, input, output)
                               : source.data();
    aedux::ToI420(data, scaling ? output.width * 4 : stride,
                  output.width, output.height, reference);
  };
  const auto convertCandidate = [&] { fused.Convert(source.data(), candidate); };
  convertReference();
  convertCandidate();
  if (reference != candidate) {
    std::fprintf(stderr, "I420 mismatch for %dx%d to %dx%d, stride %zu\n",
                 input.width, input.height, output.width, output.height, stride);
    std::exit(1);
  }
  if (!benchmark) return;
  for (int run = 0; run < 3; ++run) {
    const auto referenceTime = MedianFrameTime(convertReference, reference);
    const auto candidateTime = MedianFrameTime(convertCandidate, candidate);
    std::printf("%dx%d to %dx%d, run %d: %.3f ms vs %.3f ms (%.1f%% faster)\n",
                input.width, input.height, output.width, output.height, run + 1,
                referenceTime, candidateTime, 100 * (1 - candidateTime / referenceTime));
  }
}
}  // namespace

int main(int argc, char** argv) {
  const bool benchmark = argc == 2 && std::string_view(argv[1]) == "--benchmark";
  const AeduxFrameSize sizes[] = {
      {3840, 2160}, {2160, 3840}, {3440, 1440}, {1919, 1079},
      {1279, 719}, {641, 481}, {3, 5}, {2, 2},
  };
  for (const auto size : sizes) {
    for (const size_t padding : {0, 17, 64}) {
      const size_t stride = static_cast<size_t>(size.width) * 4 + padding;
      const auto pixels = SamplePixels(size, stride);
      for (const int preset : {1080, 720, 540}) {
        Check(size, stride, pixels, preset,
              benchmark && size.width == 3840 && padding == 64);
      }
    }
  }
}
