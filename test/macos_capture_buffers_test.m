#import <Foundation/Foundation.h>
#import "../native/macos_capture_buffers.h"
#include <assert.h>

static CVPixelBufferPoolRef MakePool(void) {
  NSDictionary *attributes = @{
    (__bridge NSString *)kCVPixelBufferWidthKey: @18,
    (__bridge NSString *)kCVPixelBufferHeightKey: @10,
    (__bridge NSString *)kCVPixelBufferPixelFormatTypeKey:
        @(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange),
    (__bridge NSString *)kCVPixelBufferIOSurfacePropertiesKey: @{},
  };
  CVPixelBufferPoolRef pool = NULL;
  assert(CVPixelBufferPoolCreate(kCFAllocatorDefault, NULL,
      (__bridge CFDictionaryRef)attributes, &pool) == kCVReturnSuccess);
  return pool;
}

static CVReturn Take(CVPixelBufferPoolRef pool, NSNumber *limit, CVPixelBufferRef *result) {
  NSDictionary *aux = @{(__bridge NSString *)kCVPixelBufferPoolAllocationThresholdKey: limit};
  return CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
      kCFAllocatorDefault, pool, (__bridge CFDictionaryRef)aux, result);
}

static void CheckCopyStrides(size_t inputStride, size_t outputStride) {
  uint8_t source[64], destination[64];
  for (size_t i = 0; i < sizeof(source); i++) source[i] = (uint8_t)i;
  memset(destination, 0xff, sizeof(destination));
  AeduxCopyPlane(source, inputStride, destination, outputStride, 5, 4);
  for (size_t row = 0; row < 4; row++) {
    for (size_t col = 0; col < outputStride; col++) {
      assert(destination[row * outputStride + col] ==
             (col < 5 ? source[row * inputStride + col] : 0xff));
    }
  }
  assert(destination[4 * outputStride] == 0xff);
}

int main(void) {
  @autoreleasepool {
    CheckCopyStrides(5, 5);
    CheckCopyStrides(5, 8);
    CheckCopyStrides(8, 5);
    CheckCopyStrides(8, 9);
    CVPixelBufferPoolRef capture = MakePool();
    CVPixelBufferRef direct[3];
    for (int i = 0; i < 3; i++) assert(Take(capture, @3, &direct[i]) == kCVReturnSuccess);
    CVPixelBufferRef frame = NULL;
    assert(Take(capture, @3, &frame) == kCVReturnWouldExceedAllocationThreshold);
    for (int i = 0; i < 3; i++) CVPixelBufferRelease(direct[i]);

    CVPixelBufferPoolRef encoder = MakePool();
    CVPixelBufferRef copies[4];
    for (int i = 0; i < 4; i++) {
      assert(Take(capture, @3, &frame) == kCVReturnSuccess);
      assert(CVPixelBufferLockBaseAddress(frame, 0) == kCVReturnSuccess);
      for (size_t plane = 0; plane < 2; plane++) {
        size_t stride = CVPixelBufferGetBytesPerRowOfPlane(frame, plane);
        size_t rows = CVPixelBufferGetHeightOfPlane(frame, plane);
        memset(CVPixelBufferGetBaseAddressOfPlane(frame, plane), 31 + i + (int)plane,
            stride * rows);
      }
      CVPixelBufferUnlockBaseAddress(frame, 0);
      assert(Take(encoder, @4, &copies[i]) == kCVReturnSuccess);
      assert(AeduxCopyNV12(frame, copies[i]) == kCVReturnSuccess);
      assert(CVPixelBufferGetIOSurface(frame) != CVPixelBufferGetIOSurface(copies[i]));
      CVPixelBufferRelease(frame);
    }
    for (int i = 0; i < 2000; i++) {
      assert(Take(capture, @3, &frame) == kCVReturnSuccess);
      CVPixelBufferRelease(frame);
    }
    assert(Take(encoder, @4, &frame) == kCVReturnWouldExceedAllocationThreshold);
    for (int i = 0; i < 4; i++) {
      assert(CVPixelBufferLockBaseAddress(copies[i], kCVPixelBufferLock_ReadOnly) == kCVReturnSuccess);
      for (size_t plane = 0; plane < 2; plane++) {
        const uint8_t *bytes = CVPixelBufferGetBaseAddressOfPlane(copies[i], plane);
        size_t stride = CVPixelBufferGetBytesPerRowOfPlane(copies[i], plane);
        size_t rows = CVPixelBufferGetHeightOfPlane(copies[i], plane);
        size_t width = CVPixelBufferGetWidthOfPlane(copies[i], plane) * (plane + 1);
        for (size_t row = 0; row < rows; row++) {
          for (size_t column = 0; column < width; column++) {
            assert(bytes[row * stride + column] == 31 + i + (int)plane);
          }
        }
      }
      CVPixelBufferUnlockBaseAddress(copies[i], kCVPixelBufferLock_ReadOnly);
    }
    for (int i = 0; i < 4; i++) CVPixelBufferRelease(copies[i]);
    assert(Take(encoder, @4, &frame) == kCVReturnSuccess);
    CVPixelBufferRelease(frame);
    CVPixelBufferPoolRelease(encoder);
    CVPixelBufferPoolRelease(capture);
  }
}
