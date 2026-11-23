#ifndef RUNNER_FRAME_REPEAT_CADENCE_H_
#define RUNNER_FRAME_REPEAT_CADENCE_H_

#include <chrono>
#include <optional>

namespace aedux {

class FrameRepeatCadence {
 public:
  using Clock = std::chrono::steady_clock;

  explicit FrameRepeatCadence(Clock::duration interval) : interval_(interval) {}

  const std::optional<Clock::time_point>& deadline() const { return deadline_; }

  void FreshFrameAt(Clock::time_point now) {
    // Give the next capture a short grace window before filling a gap.
    deadline_ = now + interval_ + interval_ / 8;
  }

  void RepeatedAt(Clock::time_point now) {
    const auto next = *deadline_ + interval_;
    // Preserve cadence through ordinary wake jitter, but skip catch-up sends.
    deadline_ = next - now >= interval_ / 2 ? next : now + interval_;
  }

  void Reset() { deadline_.reset(); }

 private:
  const Clock::duration interval_;
  std::optional<Clock::time_point> deadline_;
};

}  // namespace aedux

#endif  // RUNNER_FRAME_REPEAT_CADENCE_H_
