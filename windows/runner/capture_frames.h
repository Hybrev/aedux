#ifndef RUNNER_CAPTURE_FRAMES_H_
#define RUNNER_CAPTURE_FRAMES_H_

#include <windows.h>

#include <memory>
#include <optional>

#include "libwebrtc.h"

namespace aedux {
class CaptureFrames {
 public:
  CaptureFrames(libwebrtc::scoped_refptr<libwebrtc::RTCVideoSource> source,
                HMONITOR monitor, int resolution, int frame_rate, bool diagnostics);
  ~CaptureFrames();

  static bool IsSupported();
  bool BeginResolutionUpdate(int resolution);
  std::optional<bool> PollResolutionUpdate();

 private:
  class Impl;
  std::unique_ptr<Impl> impl_;
};
}  // namespace aedux

#endif
