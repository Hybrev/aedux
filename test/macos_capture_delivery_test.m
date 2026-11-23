#import <WebRTC/WebRTC.h>
#import "../macos/Runner/CaptureDelivery.h"
#include <assert.h>

@interface FrameSink : NSObject <RTCVideoCapturerDelegate>
@property(nonatomic, readonly) NSMutableArray<RTCVideoFrame *> *frames;
@property(nonatomic) int64_t waitForTimestamp;
@property(nonatomic) NSUInteger waitForCount;
@property(nonatomic, strong) dispatch_semaphore_t delivered;
@end

@implementation FrameSink
- (instancetype)init {
  if ((self = [super init])) {
    _frames = [NSMutableArray array];
    _delivered = dispatch_semaphore_create(0);
  }
  return self;
}

- (void)capturer:(RTCVideoCapturer *)capturer didCaptureVideoFrame:(RTCVideoFrame *)frame {
  [self.frames addObject:frame];
  if (frame.timeStampNs == self.waitForTimestamp || self.frames.count == self.waitForCount) {
    dispatch_semaphore_signal(self.delivered);
  }
}
@end

static SCStreamConfiguration *Configuration(size_t width, size_t height) {
  SCStreamConfiguration *configuration = [[SCStreamConfiguration alloc] init];
  configuration.width = width;
  configuration.height = height;
  return configuration;
}

static void SubmitWithStatus(CaptureDelivery *delivery, size_t width, size_t height,
                             int64_t timestamp, SCFrameStatus status) {
  CVPixelBufferRef pixels = NULL;
  NSDictionary *attributes = @{(__bridge NSString *)kCVPixelBufferIOSurfacePropertiesKey: @{}};
  assert(CVPixelBufferCreate(kCFAllocatorDefault, width, height,
      kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
      (__bridge CFDictionaryRef)attributes, &pixels) == kCVReturnSuccess);
  CMVideoFormatDescriptionRef format = NULL;
  assert(CMVideoFormatDescriptionCreateForImageBuffer(kCFAllocatorDefault,
      pixels, &format) == noErr);
  CMSampleTimingInfo time = {kCMTimeInvalid, CMTimeMake(timestamp, 1), kCMTimeInvalid};
  CMSampleBufferRef sample = NULL;
  assert(CMSampleBufferCreateReadyWithImageBuffer(kCFAllocatorDefault,
      pixels, format, &time, &sample) == noErr);
  CFArrayRef attachments = CMSampleBufferGetSampleAttachmentsArray(sample, true);
  CFMutableDictionaryRef attributesForSample = (CFMutableDictionaryRef)CFArrayGetValueAtIndex(
      attachments, 0);
  CFDictionarySetValue(attributesForSample, (__bridge CFStringRef)SCStreamFrameInfoStatus,
                       (__bridge CFNumberRef)@(status));
  [delivery submitSample:sample];
  CFRelease(sample);
  CFRelease(format);
  CVPixelBufferRelease(pixels);
}

static void Submit(CaptureDelivery *delivery, size_t width, size_t height, int64_t timestamp) {
  SubmitWithStatus(delivery, width, height, timestamp, SCFrameStatusComplete);
}

static void WaitForRetry(dispatch_queue_t queue) {
  dispatch_semaphore_t completed = dispatch_semaphore_create(0);
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 80 * NSEC_PER_MSEC), queue, ^{
    dispatch_semaphore_signal(completed);
  });
  assert(dispatch_semaphore_wait(completed,
      dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)) == 0);
}

static void CheckRepeatCadence(void) {
  dispatch_queue_t queue = dispatch_queue_create("aedux.repeat.test", DISPATCH_QUEUE_SERIAL);
  FrameSink *sink = [[FrameSink alloc] init];
  SCStreamConfiguration *initial = Configuration(18, 10);
  SCStreamConfiguration *target = Configuration(32, 18);
  CaptureDelivery *delivery = [[CaptureDelivery alloc]
      initWithDelegate:sink queue:queue configuration:initial frameRate:60 diagnostics:NO];
  WaitForRetry(queue);
  dispatch_sync(queue, ^{
    assert(sink.frames.count == 0);
    sink.waitForCount = 4;
    Submit(delivery, 18, 10, 1);
    SubmitWithStatus(delivery, 18, 10, 2, SCFrameStatusIdle);
  });
  assert(dispatch_semaphore_wait(sink.delivered,
      dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC)) == 0);

  __block NSUInteger suspendedCount;
  dispatch_sync(queue, ^{
    RTCVideoFrame *first = sink.frames.firstObject;
    RTCVideoFrame *repeat = sink.frames.lastObject;
    assert(repeat.buffer == first.buffer);
    assert(repeat.timeStampNs > sink.frames[sink.frames.count - 2].timeStampNs);
    Submit(delivery, 18, 10, 1);
    assert(sink.frames.lastObject.buffer != first.buffer);
    assert(sink.frames.lastObject.timeStampNs > repeat.timeStampNs);
    SubmitWithStatus(delivery, 18, 10, 3, SCFrameStatusSuspended);
    suspendedCount = sink.frames.count;
  });
  WaitForRetry(queue);
  dispatch_sync(queue, ^{
    assert(sink.frames.count == suspendedCount);
    sink.waitForCount = suspendedCount + 2;
    Submit(delivery, 18, 10, 4);
  });
  assert(dispatch_semaphore_wait(sink.delivered,
      dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC)) == 0);

  [delivery expectConfiguration:target];
  __block NSUInteger resizeCount;
  dispatch_sync(queue, ^{ resizeCount = sink.frames.count; });
  WaitForRetry(queue);
  dispatch_sync(queue, ^{
    assert(sink.frames.count == resizeCount);
    sink.waitForCount = resizeCount + 1;
  });
  [delivery restoreConfiguration:initial];
  assert(dispatch_semaphore_wait(sink.delivered,
      dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC)) == 0);

  [delivery expectConfiguration:target];
  dispatch_sync(queue, ^{
    Submit(delivery, 32, 18, 5);
    assert(sink.frames.lastObject.width == 32);
    [delivery deactivate];
    resizeCount = sink.frames.count;
  });
  WaitForRetry(queue);
  dispatch_sync(queue, ^{ assert(sink.frames.count == resizeCount); });
}

int main(void) {
  @autoreleasepool {
    dispatch_queue_t queue = dispatch_queue_create("aedux.delivery.test", DISPATCH_QUEUE_SERIAL);
    FrameSink *sink = [[FrameSink alloc] init];
    SCStreamConfiguration *initial = Configuration(18, 10);
    CaptureDelivery *delivery = [[CaptureDelivery alloc]
        initWithDelegate:sink queue:queue configuration:initial frameRate:1 diagnostics:NO];
    dispatch_sync(queue, ^{
      for (int64_t index = 1; index <= 7; ++index) Submit(delivery, 18, 10, index);
      assert(sink.frames.count == 5);
      sink.waitForTimestamp = 7 * NSEC_PER_SEC;
      // The newest buffer is still in the repeat cache.
      [sink.frames removeObjectAtIndex:0];
    });
    assert(dispatch_semaphore_wait(sink.delivered,
        dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)) == 0);

    dispatch_sync(queue, ^{
      assert(sink.frames.count == 5);
      assert(sink.frames.lastObject.timeStampNs == 7 * NSEC_PER_SEC);
      Submit(delivery, 18, 10, 8);
      [delivery expectConfiguration:Configuration(32, 18)];
      Submit(delivery, 18, 10, 9);
      assert(sink.frames.count == 5);
    });
    WaitForRetry(queue);
    dispatch_sync(queue, ^{
      assert(sink.frames.count == 5);
      for (int64_t index = 10; index <= 15; ++index) Submit(delivery, 32, 18, index);
      assert(sink.frames.count == 10);
      Submit(delivery, 18, 10, 16);
      assert(sink.frames.count == 10);
      assert(sink.frames.lastObject.width == 32);
      assert(sink.frames.lastObject.timeStampNs == 14 * NSEC_PER_SEC);
      [delivery deactivate];
      [sink.frames removeLastObject];
    });
    WaitForRetry(queue);
    dispatch_sync(queue, ^{
      Submit(delivery, 32, 18, 16);
      assert(sink.frames.count == 9);
    });
    CaptureDelivery *mirror = [[CaptureDelivery alloc]
        initWithDelegate:sink queue:queue configuration:initial frameRate:1 diagnostics:NO];
    SCStreamConfiguration *target = Configuration(32, 18);
    [mirror expectConfiguration:target];
    dispatch_sync(queue, ^{
      [sink.frames removeAllObjects];
      Submit(mirror, 18, 10, 1);
      Submit(mirror, 32, 18, 2);
      Submit(mirror, 18, 10, 3);
      assert(sink.frames.count == 2 && sink.frames.lastObject.timeStampNs == 2 * NSEC_PER_SEC);
    });

    // A failed native update can arrive after the first frame at the proposed size.
    [mirror restoreConfiguration:initial];
    dispatch_sync(queue, ^{
      Submit(mirror, 32, 18, 4);
      Submit(mirror, 18, 10, 5);
      assert(sink.frames.count == 3 && sink.frames.lastObject.width == 18);
    });

    // Supersede an idle target. No callback at the intermediate size is required.
    [mirror expectConfiguration:target];
    [mirror expectConfiguration:Configuration(40, 20)];
    dispatch_sync(queue, ^{
      Submit(mirror, 32, 18, 6);
      Submit(mirror, 18, 10, 7);
      Submit(mirror, 40, 20, 8);
      Submit(mirror, 18, 10, 9);
      assert(sink.frames.count == 5 && sink.frames.lastObject.timeStampNs == 8 * NSEC_PER_SEC);
    });
    [mirror deactivate];
    for (int64_t index = 15; index < 18; ++index) {
      CaptureDelivery *restart = [[CaptureDelivery alloc]
          initWithDelegate:sink queue:queue configuration:initial frameRate:1 diagnostics:NO];
      dispatch_sync(queue, ^{
        [sink.frames removeAllObjects];
        Submit(restart, 18, 10, index);
        assert(sink.frames.count == 1);
        assert(sink.frames.lastObject.timeStampNs == index * (int64_t)NSEC_PER_SEC);
        [restart deactivate];
      });
    }
    CheckRepeatCadence();
  }
  return 0;
}
