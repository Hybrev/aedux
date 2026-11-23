#include "capture_diagnostics.h"

#include <sstream>

namespace aedux {
using namespace libwebrtc;

void CaptureDiagnostics::Captured(bool replaced) {
  if (!enabled_) return;
  ++captured_;
  if (replaced) ++skipped_;
}

void CaptureDiagnostics::Skipped() {
  if (enabled_) ++skipped_;
}

void CaptureDiagnostics::Delivered(CaptureClock::duration readback,
                                   CaptureClock::duration scaling,
                                   CaptureClock::duration conversion) {
  if (!enabled_) return;
  ++delivered_;
  readback_ += readback;
  cpu_scaling_ += scaling;
  conversion_ += conversion;
}

void CaptureDiagnostics::Repeated() {
  if (enabled_) ++repeated_;
}

void CaptureDiagnostics::LogCpuFallback() {
  if (enabled_ && !fallback_logged_) {
    OutputDebugStringA("Aedux Windows capture: using CPU scaling\n");
    fallback_logged_ = true;
  }
}

void CaptureDiagnostics::LogInterval(AeduxFrameSize output) {
  if (!enabled_) return;
  const auto now = CaptureClock::now();
  const std::chrono::duration<double> elapsed = now - interval_start_;
  if (elapsed < std::chrono::seconds(6)) return;
  std::ostringstream log;
  log << "Aedux Windows capture " << output.width << 'x' << output.height
      << " capture_fps=" << captured_ / elapsed.count()
      << " delivered_fps=" << (delivered_ + repeated_) / elapsed.count()
      << " fresh_fps=" << delivered_ / elapsed.count()
      << " repeated_fps=" << repeated_ / elapsed.count()
      << " skipped=" << skipped_;
  if (delivered_) {
    using Milliseconds = std::chrono::duration<double, std::milli>;
    log << " readback_wait_ms=" << Milliseconds(readback_).count() / delivered_
        << " cpu_scale_ms=" << Milliseconds(cpu_scaling_).count() / delivered_
        << " i420_ms=" << Milliseconds(conversion_).count() / delivered_;
  }
  log << '\n';
  OutputDebugStringA(log.str().c_str());
  interval_start_ = now;
  captured_ = delivered_ = repeated_ = skipped_ = 0;
  readback_ = cpu_scaling_ = conversion_ = {};
}

std::vector<WindowsCapture::SenderStats> VideoSenderStats(
    const vector<scoped_refptr<MediaRTCStats>>& reports) {
  std::vector<WindowsCapture::SenderStats> result;
  const auto count = reports.size();
  for (decltype(reports.size()) i = 0; i < count; ++i) {
    const auto report = reports[i];
    if (report->type().std_string() != "outbound-rtp") continue;
    WindowsCapture::SenderStats stats{
        report->id().std_string(), static_cast<double>(report->timestamp_us()), {}};
    const auto members = report->Members();
    const auto member_count = members.size();
    for (decltype(members.size()) j = 0; j < member_count; ++j) {
      const auto member = members[j];
      if (!member->IsDefined()) continue;
      const auto name = member->GetName().std_string();
      if (name != "framesPerSecond" && name != "framesEncoded" &&
          name != "totalEncodeTime" && name != "frameWidth" && name != "frameHeight") {
        continue;
      }
      switch (member->GetType()) {
        case RTCStatsMember::Type::kDouble:
          stats.values.emplace_back(name, member->ValueDouble());
          break;
        case RTCStatsMember::Type::kUint32:
          stats.values.emplace_back(name, member->ValueUint32());
          break;
        case RTCStatsMember::Type::kUint64:
          stats.values.emplace_back(name, static_cast<double>(member->ValueUint64()));
          break;
        default:
          break;
      }
    }
    if (!stats.values.empty()) result.push_back(std::move(stats));
  }
  return result;
}

}  // namespace aedux
