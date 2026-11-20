import 'dart:io';
import 'dart:ui' show DisplayFeature, DisplayFeatureType, DisplayFeatureState;

import 'package:aedux/session/local_link.dart';
import 'package:aedux/session/receiver_controller.dart';
import 'package:aedux/ui/receiver_page.dart';
import 'package:aedux/ui/shared.dart';
import 'package:aedux/ui/viewer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('Pairing actions remain reachable on a narrow cover screen', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(310, 620));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final controller = ReceiverController(LocalStore(Directory.systemTemp));
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: aeduxTheme(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: ReceiverPage(controller),
      ),
    );

    await tester.scrollUntilVisible(find.text('Enter code manually'), 160);
    await tester.ensureVisible(find.text('Enter code manually'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Enter code manually'));
    await tester.pumpAndSettle();
    expect(find.text('Computer address'), findsOneWidget);
    expect(find.text('Pairing code'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Request pairing'),
      160,
      scrollable: find.ancestor(
        of: find.byType(SliverList),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.tap(find.text('Request pairing'));
    await tester.pumpAndSettle();
    expect(find.text('Enter a phone name up to 80 characters.'), findsNothing);
    expect(
      find.text('Enter the full pairing code shown on the computer.'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  test('Viewer chooses an unobstructed pane on a half-open device', () {
    final media = MediaQueryData(
      size: const Size(840, 540),
      displayFeatures: const [
        DisplayFeature(
          bounds: Rect.fromLTWH(0, 300, 840, 0),
          type: DisplayFeatureType.fold,
          state: DisplayFeatureState.postureHalfOpened,
        ),
      ],
    );
    expect(largestPane(media), const Rect.fromLTWH(0, 0, 840, 300));
  });

  test('Viewer fills a flat screen across a non-obstructing crease', () {
    final media = MediaQueryData(
      size: const Size(840, 540),
      displayFeatures: const [
        DisplayFeature(
          bounds: Rect.fromLTWH(420, 0, 0, 540),
          type: DisplayFeatureType.fold,
          state: DisplayFeatureState.postureFlat,
        ),
      ],
    );
    expect(largestPane(media), const Rect.fromLTWH(0, 0, 840, 540));
  });
}
