import 'dart:math' as math;

/// Physical pixels, independent of Flutter layout and host display scaling.
class DisplaySize {
  const DisplaySize._(this.width, this.height);

  static const fallback = DisplaySize._(1920, 1080);
  static const minEdge = 320;
  static const maxEdge = 4096;
  static const maxPixels = 4096 * 2160;

  final int width;
  final int height;

  static DisplaySize? parse(Object? value) {
    if (value is! Map) return null;
    final width = value['width'];
    final height = value['height'];
    if (width is! int ||
        height is! int ||
        width < minEdge ||
        height < minEdge ||
        width > maxEdge ||
        height > maxEdge ||
        width * height > maxPixels) {
      return null;
    }
    return DisplaySize._(width, height);
  }

  /// Native reports include scaled video and backing sizes outside input limits.
  static DisplaySize? fromCapture(Object? width, Object? height) =>
      width is int && height is int && width > 0 && height > 0
      ? DisplaySize._(width, height)
      : null;

  static DisplaySize? fromViewport(double width, double height) {
    if (!width.isFinite || !height.isFinite || width <= 0 || height <= 0) {
      return null;
    }
    final scale = math.min(
      1.0,
      math.min(
        maxEdge / math.max(width, height),
        math.sqrt(maxPixels / (width * height)),
      ),
    );
    return parse({
      'width': scale == 1 ? width.round() : (width * scale).floor(),
      'height': scale == 1 ? height.round() : (height * scale).floor(),
    });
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
  ExtendDisplay(this.monitor, {required int videoLines, this.fallbackReason})
    : video = monitor.videoSize(videoLines);

  ExtendDisplay.applied(CaptureDimensions dimensions, {this.fallbackReason})
    : monitor = dimensions.monitor,
      video = dimensions.video;

  final DisplaySize monitor;
  final DisplaySize video;
  final String? fallbackReason;

  ExtendDisplay withVideoLines(int lines) =>
      ExtendDisplay(monitor, videoLines: lines, fallbackReason: fallbackReason);
}
