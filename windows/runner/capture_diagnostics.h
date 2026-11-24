#ifndef RUNNER_CAPTURE_DIAGNOSTICS_H_
#define RUNNER_CAPTURE_DIAGNOSTICS_H_

#include <chrono>

#include "rtc_peerconnection.h"
#include "windows_capture.h"
#include "../../native/stream_size.h"

namespace aedux {
using CaptureClock = std::chrono::steady_clock;

class CaptureDiagnostics {
 public:
  explicit CaptureDiagnostics(bool enabled) : enabled_(enabled) {}
  void Captured(bool replaced);
  void Skipped();
  void Delivered(CaptureClock::duration readback, CaptureClock::duration scaling,
                 CaptureClock::duration conversion);
  void Repeated();
  void LogCpuFallback();
  void LogInterval(AeduxFrameSize output);

 private:
  const bool enabled_;
  CaptureClock::time_point interval_start_ = CaptureClock::now();
  CaptureClock::duration readback_{};
  CaptureClock::duration cpu_scaling_{};
  CaptureClock::duration conversion_{};
  int captured_ = 0;
  int delivered_ = 0;
  int repeated_ = 0;
  int skipped_ = 0;
  bool fallback_logged_ = false;
};

std::vector<WindowsCapture::SenderStats> VideoSenderStats(
    const libwebrtc::vector<libwebrtc::scoped_refptr<libwebrtc::MediaRTCStats>>& reports);
}  // namespace aedux

#endif
