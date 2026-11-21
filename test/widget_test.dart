import 'dart:io';
import 'dart:ui' show DisplayFeature, DisplayFeatureType, DisplayFeatureState;

import 'package:aedux/platform/desktop_capture.dart';
import 'package:aedux/session/display_size.dart';
import 'package:aedux/session/host_service.dart';
import 'package:aedux/session/local_link.dart';
import 'package:aedux/session/receiver_controller.dart';
import 'package:aedux/session/receiver_saved_hosts.dart';
import 'package:aedux/ui/host_page.dart';
import 'package:aedux/ui/receiver_page.dart';
import 'package:aedux/ui/shared.dart';
import 'package:aedux/ui/viewer.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class ResolutionTestHost extends HostService {
  ResolutionTestHost(LocalStore store, HostIdentity identity)
    : super(store, identity, DesktopCapture(), 'Test computer');

  bool active = true;
  bool applying = false;
  DisplaySize? extendSize;
  StreamResolution selected = StreamResolution.p1080;

  @override
  bool get listening => true;
  @override
  StreamResolution get resolution => selected;
  @override
  bool get updatingResolution => applying;
  @override
  String? get connectedDevice => active ? 'Test phone' : null;
  @override
  DisplayMode? get activeMode => active ? DisplayMode.mirror : null;
  @override
  DisplaySize? get customExtendSize => extendSize;

  @override
  Future<void> saveExtendSize(DisplaySize? size) async {
    extendSize = size;
    notifyListeners();
  }

  @override
  Future<void> selectResolution(StreamResolution resolution) async {
    selected = resolution;
    applying = true;
    notifyListeners();
  }

  @override
  Future<void> endSession() async {
    applying = false;
    active = false;
    notifyListeners();
  }
}

void main() {
  testWidgets(
    'Host can open the resolution menu by keyboard and disconnect while applying',
    (tester) async {
      final host = (await tester.runAsync(() async {
        final directory = await Directory.systemTemp.createTemp(
          'aedux-host-view-',
        );
        addTearDown(() => directory.delete(recursive: true));
        final store = LocalStore(directory);
        return ResolutionTestHost(store, await HostIdentity.load(store));
      }))!;
      addTearDown(host.dispose);
      tester.view.physicalSize = const Size(1200, 960);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(theme: aeduxTheme(), home: HostPage(host)),
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      await tester.tap(find.text('720p').hitTestable());
      await tester.pumpAndSettle();
      expect(host.resolution, StreamResolution.p720);
      expect(find.text('Updating stream resolution…'), findsOneWidget);

      await tester.tap(find.text('Disconnect'));
      await tester.pumpAndSettle();
      expect(host.activeMode, isNull);
      expect(find.text('Display settings'), findsOneWidget);
      expect(find.text('720p'), findsOneWidget);
    },
  );

  testWidgets('Host edits and resets the Extend monitor size', (tester) async {
    final host = (await tester.runAsync(() async {
      final directory = await Directory.systemTemp.createTemp(
        'aedux-extend-view-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final store = LocalStore(directory);
      return ResolutionTestHost(store, await HostIdentity.load(store))
        ..active = false;
    }))!;
    addTearDown(host.dispose);
    tester.view.physicalSize = const Size(1200, 960);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(theme: aeduxTheme(), home: HostPage(host)),
    );

    await tester.tap(find.text('Match client display'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Custom size').hitTestable());
    await tester.pumpAndSettle();
    final width = find.byType(TextField).first;
    final height = find.byType(TextField).last;
    await tester.enterText(width, '4097');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Enter 320 to 4096'), findsOneWidget);
    expect(host.customExtendSize, isNull);
    await tester.enterText(width, '1200');
    await tester.enterText(height, '1920');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Edit 1200 × 1920 px'), findsOneWidget);

    await tester.tap(find.text('Edit 1200 × 1920 px'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(host.customExtendSize?.toString(), '1200 × 1920');

    await tester.tap(find.text('Custom size'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Match client display').hitTestable());
    await tester.pumpAndSettle();
    expect(host.customExtendSize, isNull);
  });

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
      scrollable: find
          .ancestor(
            of: find.byType(SliverList),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.ensureVisible(find.text('Enter code manually'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Enter code manually'));
    await tester.pumpAndSettle();
    expect(find.text('Enter pairing code'), findsOneWidget);
    final formScroll = find
        .ancestor(
          of: find.byType(SliverList),
          matching: find.byType(Scrollable),
        )
        .first;
    for (final field in ['Computer address', 'Pairing code']) {
      await tester.scrollUntilVisible(
        find.text(field),
        160,
        scrollable: formScroll,
      );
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
    final error = find.text(
      'Enter the full pairing code shown on the computer.',
    );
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
    final store = LocalStore(Directory.systemTemp);
    final hosts = ReceiverSavedHosts(store);
    final controller = ReceiverController(store, hosts: hosts);
    addTearDown(controller.dispose);
    final computer = PairedHost(
      HostAddress('192.0.2.1', List.filled(64, 'a').join()),
      'Workstation',
      'test-token',
    );
    hosts.remember(computer);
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
    expect(
      tester.getTopLeft(connect).dy,
      greaterThan(tester.getTopLeft(paired).dy),
    );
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
