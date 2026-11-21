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

  DisplaySize get videoSize => DisplaySize._(width & ~1, height & ~1);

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
  const ExtendDisplay(this.monitor, {this.fallbackReason});

  final DisplaySize monitor;
  final String? fallbackReason;

  DisplaySize get video => monitor.videoSize;
}
