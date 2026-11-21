#import <WebRTC/WebRTC.h>
#import "../macos/Runner/CaptureDelivery.h"
#include <assert.h>

@interface FrameSink : NSObject <RTCVideoCapturerDelegate>
@property(nonatomic, readonly) NSMutableArray<RTCVideoFrame *> *frames;
@property(nonatomic) int64_t waitForTimestamp;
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
  if (frame.timeStampNs == self.waitForTimestamp) dispatch_semaphore_signal(self.delivered);
}
@end

static SCStreamConfiguration *Configuration(size_t width, size_t height) {
  SCStreamConfiguration *configuration = [[SCStreamConfiguration alloc] init];
  configuration.width = width;
  configuration.height = height;
  return configuration;
}

static void Submit(CaptureDelivery *delivery, size_t width, size_t height, int64_t timestamp) {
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
  [delivery submitSample:sample];
  CFRelease(sample);
  CFRelease(format);
  CVPixelBufferRelease(pixels);
}

static void WaitForRetry(dispatch_queue_t queue) {
  dispatch_semaphore_t completed = dispatch_semaphore_create(0);
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 80 * NSEC_PER_MSEC), queue, ^{
    dispatch_semaphore_signal(completed);
  });
  assert(dispatch_semaphore_wait(completed,
      dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)) == 0);
}

int main(void) {
  @autoreleasepool {
    dispatch_queue_t queue = dispatch_queue_create("aedux.delivery.test", DISPATCH_QUEUE_SERIAL);
    FrameSink *sink = [[FrameSink alloc] init];
    CaptureDelivery *delivery = [[CaptureDelivery alloc]
        initWithDelegate:sink queue:queue detachSurfaces:YES diagnostics:NO];
    delivery.configuration = Configuration(18, 10);
    dispatch_sync(queue, ^{
      for (int64_t index = 1; index <= 6; ++index) Submit(delivery, 18, 10, index);
      assert(sink.frames.count == 4);
      sink.waitForTimestamp = 6 * NSEC_PER_SEC;
      [sink.frames removeLastObject];
    });
    assert(dispatch_semaphore_wait(sink.delivered,
        dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)) == 0);

    dispatch_sync(queue, ^{
      assert(sink.frames.count == 4);
      assert(sink.frames.lastObject.timeStampNs == 6 * NSEC_PER_SEC);
      Submit(delivery, 18, 10, 7);
      delivery.configuration = Configuration(32, 18);
      Submit(delivery, 18, 10, 8);
      assert(sink.frames.count == 4);
    });
    WaitForRetry(queue);
    dispatch_sync(queue, ^{
      assert(sink.frames.count == 4);
      for (int64_t index = 9; index <= 13; ++index) Submit(delivery, 32, 18, index);
      assert(sink.frames.count == 8);
      assert(sink.frames.lastObject.width == 32);
      assert(sink.frames.lastObject.timeStampNs == 12 * NSEC_PER_SEC);
      [delivery deactivate];
      [sink.frames removeLastObject];
    });
    WaitForRetry(queue);
    dispatch_sync(queue, ^{
      Submit(delivery, 32, 18, 14);
      assert(sink.frames.count == 7);
    });
    for (int64_t index = 15; index < 18; ++index) {
      CaptureDelivery *restart = [[CaptureDelivery alloc]
          initWithDelegate:sink queue:queue detachSurfaces:YES diagnostics:NO];
      restart.configuration = Configuration(18, 10);
      dispatch_sync(queue, ^{
        [sink.frames removeAllObjects];
        Submit(restart, 18, 10, index);
        assert(sink.frames.count == 1);
        assert(sink.frames.lastObject.timeStampNs == index * (int64_t)NSEC_PER_SEC);
        [restart deactivate];
      });
    }
  }
}
