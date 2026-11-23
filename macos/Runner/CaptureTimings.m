#import "CaptureTimings.h"

#import <ScreenCaptureKit/ScreenCaptureKit.h>

#include <math.h>
#include <os/log.h>
#include <stdlib.h>

enum { kSecondBuckets = 2, kTimingSamples = 512 };
static const double kIntervalSeconds = (double)kSecondBuckets;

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
  double p99 = samples->values[(count * 99 + 99) / 100 - 1];
  [log appendFormat:@" %@_p50_ms=%.2f %@_p95_ms=%.2f %@_p99_ms=%.2f",
      label, median, label, p95, label, p99];
  samples->count = 0;
}

@implementation CaptureTimings {
  CMTime _intervalStart;
  unsigned int _frameCount;
  unsigned int _repeatCount;
  unsigned int _framesPerSecond[kSecondBuckets];
  unsigned int _callbackCount;
  unsigned int _acceptedCount;
  unsigned int _mismatchCount;
  unsigned int _idleCount;
  unsigned int _blankCount;
  unsigned int _inactiveCount;
  CMTime _lastHandoff;
  CaptureTimingSamples _handoffGaps;
  unsigned int _poolStalls;
  unsigned int _replacedCount;
  CaptureTimingSamples _displayToCallback;
  CaptureTimingSamples _callbackToWebRTC;
  CaptureTimingSamples _copyTimes;
}

- (instancetype)init {
  if ((self = [super init])) {
    _intervalStart = CMClockGetTime(CMClockGetHostTimeClock());
  }
  return self;
}

- (void)logIfDueAt:(CMTime)arrival width:(size_t)width height:(size_t)height {
  double elapsed = CMTimeGetSeconds(CMTimeSubtract(arrival, _intervalStart));
  if (elapsed >= kIntervalSeconds) {
    unsigned int minimum = _framesPerSecond[0];
    for (size_t i = 0; i < kSecondBuckets; i++) {
      minimum = MIN(minimum, _framesPerSecond[i]);
      _framesPerSecond[i] = 0;
    }
    NSMutableString *log = [NSMutableString stringWithFormat:
        @"Aedux macOS capture %zux%zu callback_fps=%.1f accepted_fps=%.1f handoff_fps=%.1f "
         "fresh_fps=%.1f repeat_fps=%.1f min_handoffs_per_second=%u "
         "idle=%u blank=%u suspended_or_stopped=%u pool_stalls=%u replaced_frames=%u size_mismatches=%u",
        width, height, _callbackCount / elapsed, _acceptedCount / elapsed, _frameCount / elapsed,
        (_frameCount - _repeatCount) / elapsed, _repeatCount / elapsed, minimum,
        _idleCount, _blankCount, _inactiveCount, _poolStalls, _replacedCount, _mismatchCount];
    AppendTiming(log, @"handoff_gap", &_handoffGaps);
    AppendTiming(log, @"display_to_callback", &_displayToCallback);
    AppendTiming(log, @"copy", &_copyTimes);
    AppendTiming(log, @"callback_to_webrtc", &_callbackToWebRTC);
    os_log(OS_LOG_DEFAULT, "%{public}@", log);
    _intervalStart = arrival;
    _frameCount = 0;
    _repeatCount = 0;
    _callbackCount = 0;
    _acceptedCount = 0;
    _mismatchCount = 0;
    _idleCount = 0;
    _blankCount = 0;
    _inactiveCount = 0;
    _poolStalls = 0;
    _replacedCount = 0;
  }
}

- (void)callbackAt:(CMTime)arrival status:(NSNumber *)status width:(size_t)width height:(size_t)height {
  [self logIfDueAt:arrival width:width height:height];
  _callbackCount++;
  switch (status.integerValue) {
    case SCFrameStatusIdle: _idleCount++; break;
    case SCFrameStatusBlank: _blankCount++; break;
    case SCFrameStatusSuspended:
    case SCFrameStatusStopped: _inactiveCount++; break;
    default: break;
  }
}

- (void)mismatchedFrame {
  _mismatchCount++;
}

- (void)copiedFrom:(CMTime)start until:(CMTime)end {
  AddTiming(&_copyTimes, start, end);
}

- (void)acceptedFrame {
  _acceptedCount++;
}

- (void)stalledOnPool {
  _poolStalls++;
}

- (void)replacedPendingFrame {
  _replacedCount++;
}

- (void)recordHandoffAt:(CMTime)handoff {
  _frameCount++;
  double elapsed = CMTimeGetSeconds(CMTimeSubtract(handoff, _intervalStart));
  if (elapsed >= 0 && elapsed < kIntervalSeconds) {
    _framesPerSecond[(size_t)elapsed]++;
  }
  AddTiming(&_handoffGaps, _lastHandoff, handoff);
  _lastHandoff = handoff;
}

- (void)recordRepeatAt:(CMTime)handoff width:(size_t)width height:(size_t)height {
  [self logIfDueAt:handoff width:width height:height];
  _repeatCount++;
  [self recordHandoffAt:handoff];
}

- (void)recordDisplayed:(CMTime)displayed arrival:(CMTime)arrival handoff:(CMTime)handoff {
  [self recordHandoffAt:handoff];
  AddTiming(&_displayToCallback, displayed, arrival);
  AddTiming(&_callbackToWebRTC, arrival, handoff);
}

@end
