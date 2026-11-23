#include <cassert>
#include <chrono>

#include "../windows/runner/frame_repeat_cadence.h"

int main() {
  using namespace std::chrono_literals;
  using aedux::FrameRepeatCadence;
  const auto start = FrameRepeatCadence::Clock::time_point{};
  for (int frames_per_second : {30, 60}) {
    const FrameRepeatCadence::Clock::duration interval =
        std::chrono::microseconds(1000000 / frames_per_second);
    const auto first_repeat = start + interval + interval / 8;
    FrameRepeatCadence cadence(interval);
    assert(!cadence.deadline());

    cadence.FreshFrameAt(start);
    assert(cadence.deadline() == first_repeat);

    cadence.RepeatedAt(first_repeat + 1ms);
    assert(cadence.deadline() == first_repeat + interval);

    const auto late_wake = start + 5 * interval;
    cadence.RepeatedAt(late_wake);
    assert(cadence.deadline() == late_wake + interval);

    const auto fresh = late_wake + 1ms;
    cadence.FreshFrameAt(fresh);
    assert(cadence.deadline() == fresh + interval + interval / 8);

    cadence.Reset();
    assert(!cadence.deadline());
  }
}
