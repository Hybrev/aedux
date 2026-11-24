import 'dart:math' as math;

/// Physical pixels, independent of Flutter layout and host display scaling.
class DisplaySize {
  const DisplaySize._(this.width, this.height);

  static const minEdge = 320;
  static const maxEdge = 4096;
  static const maxPixels = 4096 * 2160;

  final int width;
  final int height;

  static DisplaySize? parse(Object? value) {
    if (value is! Map) return null;
    return fromCapture(value['width'], value['height']);
  }

  /// Viewport and capture measurements can lie outside the monitor limits.
  static DisplaySize? fromCapture(Object? width, Object? height) =>
      width is int && height is int && width > 0 && height > 0
      ? DisplaySize._(width, height)
      : null;

  static DisplaySize? fromViewport(double width, double height) {
    if (!width.isFinite || !height.isFinite || width <= 0 || height <= 0) {
      return null;
    }
    return fromCapture(width.round(), height.round());
  }

  DisplaySize fitMonitor() {
    final smallest = math.min(width, height);
    final largest = math.max(width, height);
    final minimumScale = minEdge / smallest;
    final maximumScale = math.min(
      maxEdge / largest,
      math.sqrt(maxPixels / (width.toDouble() * height)),
    );
    final scale = math.min(math.max(1.0, minimumScale), maximumScale);
    if (scale == 1 && smallest >= minEdge) return this;
    return DisplaySize._(
      (width * scale).floor().clamp(minEdge, maxEdge),
      (height * scale).floor().clamp(minEdge, maxEdge),
    );
  }

  DisplaySize videoSize(int lines) {
    var videoWidth = width;
    var videoHeight = height;
    if (lines > 0) {
      // Same bounding box and integer rounding as native/stream_size.h.
      final longEdge = lines * 16 ~/ 9;
      final maxWidth = width >= height ? longEdge : lines;
      final maxHeight = width >= height ? lines : longEdge;
      if (width > maxWidth || height > maxHeight) {
        if (width * maxHeight >= height * maxWidth) {
          videoWidth = maxWidth;
          videoHeight = height * maxWidth ~/ width;
        } else {
          videoWidth = width * maxHeight ~/ height;
          videoHeight = maxHeight;
        }
      }
    }
    return DisplaySize._(videoWidth & ~1, videoHeight & ~1);
  }

  Map<String, int> toJson() => {'width': width, 'height': height};

  @override
  String toString() => '$width × $height';

  @override
  bool operator ==(Object other) =>
      other is DisplaySize && width == other.width && height == other.height;

  @override
  int get hashCode => Object.hash(width, height);
}

typedef CaptureDimensions = ({DisplaySize monitor, DisplaySize video});

class ExtendDisplay {
  ExtendDisplay(this.monitor, {required int videoLines})
    : video = monitor.videoSize(videoLines);

  ExtendDisplay.applied(CaptureDimensions dimensions)
    : monitor = dimensions.monitor,
      video = dimensions.video;

  final DisplaySize monitor;
  final DisplaySize video;

  ExtendDisplay withVideoLines(int lines) =>
      ExtendDisplay(monitor, videoLines: lines);
}
