import 'package:material_ui/material_ui.dart';

Iterable<Rect> displayPanes(MediaQueryData media) =>
    DisplayFeatureSubScreen.subScreensInBounds(
      Offset.zero & media.size,
      DisplayFeatureSubScreen.avoidBounds(media),
    );

Rect largestPane(MediaQueryData media) {
  final bounds = Offset.zero & media.size;
  final panes = displayPanes(media);
  return panes.fold(bounds, (Rect best, Rect pane) {
    final area = pane.width * pane.height;
    final bestArea = best.width * best.height;
    if (best == bounds ||
        area > bestArea ||
        (area == bestArea &&
            (pane.top < best.top ||
                (pane.top == best.top && pane.left < best.left)))) {
      return pane;
    }
    return best;
  });
}
