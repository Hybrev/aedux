#import "CaptureTimings.h"

#include <math.h>
#include <os/log.h>
#include <stdlib.h>

enum { kTimingSamples = 512 };

typedef struct {
  double values[kTimingSamples];
  size_t count;
} CaptureTimingSamples;

static void AddTiming(CaptureTimingSamples *samples, CMTime start, CMTime end) {
  if (samples->count >= kTimingSamples || !CMTIME_IS_NUMERIC(start)) return;
  double milliseconds = CMTimeGetSeconds(CMTimeSubtract(end, start)) * 1000;
  if (isfinite(milliseconds) && milliseconds >= 0) {
    samples->values[samples->count++] = milliseconds;
  }
}

static int CompareTiming(const void *left, const void *right) {
  double a = *(const double *)left;
  double b = *(const double *)right;
  return (a > b) - (a < b);
}

static void AppendTiming(NSMutableString *log, NSString *label, CaptureTimingSamples *samples) {
  size_t count = samples->count;
  if (count == 0) return;
  qsort(samples->values, count, sizeof(double), CompareTiming);
  double median = (samples->values[(count - 1) / 2] + samples->values[count / 2]) / 2;
  double p95 = samples->values[(count * 95 + 99) / 100 - 1];
  [log appendFormat:@" %@_p50_ms=%.2f %@_p95_ms=%.2f", label, median, label, p95];
  samples->count = 0;
}

@implementation CaptureTimings {
  CMTime _intervalStart;
  unsigned int _frameCount;
  unsigned int _replacedCount;
  CaptureTimingSamples _displayToCallback;
  CaptureTimingSamples _callbackToWebRTC;
}

- (instancetype)init {
  if ((self = [super init])) {
    _intervalStart = CMClockGetTime(CMClockGetHostTimeClock());
  }
  return self;
}

- (void)replacedPendingFrame {
  _replacedCount++;
}

- (void)recordWidth:(size_t)width height:(size_t)height displayed:(CMTime)displayed
            arrival:(CMTime)arrival handoff:(CMTime)handoff {
  _frameCount++;
  AddTiming(&_displayToCallback, displayed, arrival);
  AddTiming(&_callbackToWebRTC, arrival, handoff);

  double elapsed = CMTimeGetSeconds(CMTimeSubtract(handoff, _intervalStart));
  if (elapsed >= 6) {
    NSMutableString *log = [NSMutableString stringWithFormat:
        @"Aedux macOS capture %zux%zu capture_fps=%.1f replaced_frames=%u",
        width, height, _frameCount / elapsed, _replacedCount];
    AppendTiming(log, @"display_to_callback", &_displayToCallback);
    AppendTiming(log, @"callback_to_webrtc", &_callbackToWebRTC);
    os_log(OS_LOG_DEFAULT, "%{public}@", log);
    _intervalStart = handoff;
    _frameCount = 0;
    _replacedCount = 0;
  }
}

@end
