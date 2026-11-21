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

  DisplaySize get landscape =>
      width < height ? DisplaySize._(height, width) : this;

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

class ExtendDisplay {
  const ExtendDisplay(
    this.monitor, {
    required this.videoLines,
    this.fallbackReason,
  });

  final DisplaySize monitor;
  final int videoLines;
  final String? fallbackReason;

  DisplaySize get video => monitor.videoSize(videoLines);

  ExtendDisplay withVideoLines(int lines) =>
      ExtendDisplay(monitor, videoLines: lines, fallbackReason: fallbackReason);
}
