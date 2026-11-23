#ifndef AEDUX_MACOS_CAPTURE_BUFFERS_H_
#define AEDUX_MACOS_CAPTURE_BUFFERS_H_

#include <CoreVideo/CoreVideo.h>
#include <string.h>

static inline void AeduxCopyPlane(const uint8_t *input, size_t inputStride,
                                  uint8_t *output, size_t outputStride,
                                  size_t bytes, size_t rows) {
  if (inputStride == bytes && outputStride == bytes) {
    memcpy(output, input, rows * bytes);
  } else {
    for (size_t row = 0; row < rows; row++) {
      memcpy(output + row * outputStride, input + row * inputStride, bytes);
    }
  }
}

static inline CVReturn AeduxCopyNV12(CVPixelBufferRef source,
                                    CVPixelBufferRef destination) {
  if (CVPixelBufferGetPixelFormatType(source) != kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ||
      CVPixelBufferGetPixelFormatType(destination) != kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ||
      CVPixelBufferGetPlaneCount(source) != 2 || CVPixelBufferGetPlaneCount(destination) != 2 ||
      CVPixelBufferGetWidth(source) != CVPixelBufferGetWidth(destination) ||
      CVPixelBufferGetHeight(source) != CVPixelBufferGetHeight(destination)) {
    return kCVReturnInvalidArgument;
  }
  CVReturn status = CVPixelBufferLockBaseAddress(source, kCVPixelBufferLock_ReadOnly);
  if (status != kCVReturnSuccess) return status;
  status = CVPixelBufferLockBaseAddress(destination, 0);
  if (status == kCVReturnSuccess) {
    for (size_t plane = 0; plane < 2; plane++) {
      const uint8_t *input = CVPixelBufferGetBaseAddressOfPlane(source, plane);
      uint8_t *output = CVPixelBufferGetBaseAddressOfPlane(destination, plane);
      const size_t inputStride = CVPixelBufferGetBytesPerRowOfPlane(source, plane);
      const size_t outputStride = CVPixelBufferGetBytesPerRowOfPlane(destination, plane);
      const size_t bytes = CVPixelBufferGetWidthOfPlane(source, plane) * (plane + 1);
      const size_t rows = CVPixelBufferGetHeightOfPlane(source, plane);
      AeduxCopyPlane(input, inputStride, output, outputStride, bytes, rows);
    }
    CVPixelBufferUnlockBaseAddress(destination, 0);
    CVBufferRemoveAllAttachments(destination);
    CVBufferPropagateAttachments(source, destination);
  }
  CVPixelBufferUnlockBaseAddress(source, kCVPixelBufferLock_ReadOnly);
  return status;
}

#endif
