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
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(310, 620);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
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

    await tester.scrollUntilVisible(
      find.text('Enter code manually'),
      160,
      scrollable: find.ancestor(
        of: find.byType(SliverList),
        matching: find.byType(Scrollable),
      ).first,
    );
    await tester.ensureVisible(find.text('Enter code manually'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Enter code manually'));
    await tester.pumpAndSettle();
    expect(find.text('Enter pairing code'), findsOneWidget);
    final formScroll = find.ancestor(
      of: find.byType(SliverList),
      matching: find.byType(Scrollable),
    ).first;
    for (final field in ['Computer address', 'Pairing code']) {
      await tester.scrollUntilVisible(find.text(field), 160, scrollable: formScroll);
      expect(find.text(field), findsOneWidget);
    }
    await tester.scrollUntilVisible(
      find.text('Request pairing'),
      160,
      scrollable: formScroll,
    );
    await tester.tap(find.text('Request pairing'));
    await tester.pumpAndSettle();
    expect(find.text('Enter a phone name up to 80 characters.'), findsNothing);
    final error = find.text('Enter the full pairing code shown on the computer.');
    await tester.scrollUntilVisible(error, -160, scrollable: formScroll);
    expect(error, findsOneWidget);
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

  testWidgets('Receiver separates panes at a hinge and stacks on resize', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(760, 760);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = ReceiverController(LocalStore(Directory.systemTemp));
    addTearDown(controller.dispose);
    final computer = PairedHost(
      HostAddress('192.0.2.1', List.filled(64, 'a').join()),
      'Workstation',
      'test-token',
    );
    controller.known[computer.host.pin] = computer;
    controller.selected = computer;

    await tester.pumpWidget(
      MaterialApp(
        theme: aeduxTheme(),
        builder: (context, child) {
          final media = MediaQuery.of(context);
          return MediaQuery(
            data: media.copyWith(
              displayFeatures: media.size.width == 760
                  ? const [
                      DisplayFeature(
                        bounds: Rect.fromLTWH(370, 0, 20, 760),
                        type: DisplayFeatureType.hinge,
                        state: DisplayFeatureState.postureFlat,
                      ),
                    ]
                  : const [],
            ),
            child: child!,
          );
        },
        home: ReceiverPage(controller),
      ),
    );

    final paired = find.text('Paired computers');
    final connect = find.text('Connect');
    expect(tester.getTopLeft(paired).dx, lessThan(370));
    expect(tester.getTopLeft(connect).dx, greaterThan(390));

    tester.view.physicalSize = const Size(390, 760);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(connect).dy, greaterThan(tester.getTopLeft(paired).dy));
    expect(controller.selected, same(computer));
    expect(tester.takeException(), isNull);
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
