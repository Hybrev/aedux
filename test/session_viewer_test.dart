import 'dart:io';
import 'dart:ui' as ui;

import 'package:aedux/session/local_link.dart';
import 'package:aedux/session/receiver_controller.dart';
import 'package:aedux/session/receiver_session.dart';
import 'package:aedux/session/receiver_performance.dart';
import 'package:aedux/ui/shared.dart';
import 'package:aedux/ui/viewer.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _previewDirectory = String.fromEnvironment('VIEWER_PREVIEW_DIR');
const _previewFont = String.fromEnvironment('VIEWER_PREVIEW_FONT');
const _previewIcons = String.fromEnvironment('VIEWER_PREVIEW_ICONS');
const _videoKey = ValueKey('synthetic stream');

void main() {
  setUpAll(() async {
    if (_previewFont.isNotEmpty) {
      await _loadFont('ViewerPreview', _previewFont);
    }
    if (_previewIcons.isNotEmpty) {
      await _loadFont('MaterialIcons', _previewIcons);
    }
  });

  for (final (label, size) in [
    ('narrow', const Size(390, 780)),
    ('wide', const Size(1040, 620)),
  ]) {
    for (final (state, status, action) in [
      (
        ReceiverState.connected,
        'Connected to Studio Mac',
        'Show session controls',
      ),
      (ReceiverState.reconnecting, 'Reconnecting…', 'Disconnect'),
      (ReceiverState.failed, 'Connection lost', 'Back to connections'),
    ]) {
      testWidgets('$label viewer shows ${state.name}', (tester) async {
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final semantics = tester.ensureSemantics();
        try {
          final preview = GlobalKey();
          await tester.pumpWidget(
            _fixture(
              size: size,
              preview: preview,
              state: state,
              onDisconnect: () {},
            ),
          );
          await tester.pumpAndSettle();

          if (state == ReceiverState.connected) {
            expect(find.bySemanticsLabel(status), findsOneWidget);
            expect(find.text('Disconnect'), findsNothing);
            expect(find.byTooltip(action), findsOneWidget);
          } else {
            expect(find.text(status), findsOneWidget);
            expect(
              find.textContaining('Extended desktop · Wi-Fi'),
              findsOneWidget,
            );
            expect(find.bySemanticsLabel(action), findsOneWidget);
          }
          final liveRegions = find.byWidgetPredicate(
            (widget) =>
                widget is Semantics && widget.properties.liveRegion == true,
          );
          expect(liveRegions, findsOneWidget);
          if (state == ReceiverState.reconnecting) {
            expect(find.text('Trying to restore the stream'), findsOneWidget);
          }
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
          await expectLater(tester, meetsGuideline(textContrastGuideline));
          expect(tester.takeException(), isNull);

          if (_previewDirectory.isNotEmpty) {
            await tester.runAsync(() async {
              final boundary =
                  preview.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary;
              final image = await boundary.toImage();
              try {
                final data = (await image.toByteData(
                  format: ui.ImageByteFormat.png,
                ))!;
                final file = File(
                  '$_previewDirectory/$label-${state.name}.png',
                );
                await file.parent.create(recursive: true);
                await file.writeAsBytes(
                  data.buffer.asUint8List(
                    data.offsetInBytes,
                    data.lengthInBytes,
                  ),
                );
              } finally {
                image.dispose();
              }
            });
          }
        } finally {
          semantics.dispose();
        }
      });
    }
  }

  testWidgets('Return to connections supports keyboard and touch', (
    tester,
  ) async {
    const size = Size(1040, 620);
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var exits = 0;
    await tester.pumpWidget(
      _fixture(
        size: size,
        state: ReceiverState.failed,
        onDisconnect: () => exits++,
      ),
    );
    final back = find.widgetWithText(FilledButton, 'Back to connections');
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    final toggle = find.widgetWithIcon(IconButton, Icons.close);
    expect(tester.widget<IconButton>(toggle).focusNode!.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(back, findsNothing);
    expect(find.byTooltip('Show session controls'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(tester.widget<FilledButton>(back).focusNode!.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.tap(back);
    expect(exits, 2);
  });

  testWidgets('Panel toggle docks at edges and preserves the stream', (
    tester,
  ) async {
    const size = Size(1040, 620);
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var state = ReceiverState.connected;
    late StateSetter update;
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) {
          update = setState;
          return _fixture(size: size, state: state, onDisconnect: () {});
        },
      ),
    );
    final video = find.byKey(_videoKey);
    final stream = tester.element(video);
    final close = find.byTooltip('Close session controls');
    final show = find.byTooltip('Show session controls');
    expect(close, findsNothing);
    expect(show, findsOneWidget);
    await tester.tap(show);
    await tester.pumpAndSettle();
    expect(close, findsOneWidget);
    expect(show, findsNothing);
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(close, findsNothing);
    expect(find.text('Disconnect'), findsNothing);
    expect(tester.element(video), same(stream));

    await tester.timedDrag(
      show,
      const Offset(-980, 255),
      const Duration(seconds: 1),
    );
    await tester.pumpAndSettle();
    expect(tester.getCenter(show).dx, closeTo(44, 1));
    final dockHeight = tester.getCenter(show).dy;
    expect(close, findsNothing);

    await tester.timedDrag(
      show,
      const Offset(330, 0),
      const Duration(seconds: 1),
    );
    await tester.pumpAndSettle();
    expect(tester.getCenter(show).dx, closeTo(44, 1));

    await tester.fling(show, const Offset(330, 0), 2000);
    await tester.pumpAndSettle();
    expect(tester.getCenter(show).dx, closeTo(996, 1));
    expect(tester.getCenter(show).dy, closeTo(dockHeight, 1));
    update(() => state = ReceiverState.failed);
    await tester.pumpAndSettle();
    expect(find.text('Back to connections'), findsOneWidget);
    expect(close, findsOneWidget);
    expect(show, findsNothing);

    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(tester.getCenter(show).dy, closeTo(dockHeight, 1));
    expect(tester.takeException(), isNull);
  });

  for (final (label, size) in [
    ('wide', const Size(1040, 620)),
    ('compact', const Size(390, 780)),
  ]) {
    testWidgets('$label controls animate independently of the video', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        _fixture(
          size: size,
          state: ReceiverState.connected,
          onDisconnect: () {},
        ),
      );
      final close = find.widgetWithIcon(IconButton, Icons.close);
      final show = find.widgetWithIcon(IconButton, Icons.tune);
      final controls = find.byType(ListView);
      final video = find.byKey(_videoKey);
      final stream = tester.element(video);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(tester.widget<IconButton>(show).focusNode!.hasFocus, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      final panelStart = tester.getTopLeft(controls);
      final videoStart = tester.getRect(video);
      await tester.pumpAndSettle();
      final panelEnd = tester.getTopLeft(controls);
      expect(
        panelStart - panelEnd,
        label == 'wide' ? const Offset(20, 0) : const Offset(0, 20),
      );
      expect(tester.element(video), same(stream));
      expect(tester.getRect(video), videoStart);
      expect(tester.widget<IconButton>(close).focusNode!.hasFocus, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(close, findsNothing);
      await tester.pumpWidget(
        _fixture(
          size: size,
          state: ReceiverState.connected,
          reduceMotion: true,
          onDisconnect: () {},
        ),
      );
      await tester.tap(show);
      await tester.pump();
      expect(tester.getTopLeft(controls), panelEnd);
      expect(tester.getRect(video), videoStart);
      expect(tester.element(video), same(stream));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Viewer retains the stream widget when a hinge forces reflow', (
    tester,
  ) async {
    var size = const Size(1040, 620);
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));

    Future<void> pump({
      List<ui.DisplayFeature> features = const [],
      double scale = 1,
    }) async {
      await tester.pumpWidget(
        _fixture(
          size: size,
          state: ReceiverState.connected,
          device: 'Studio workstation with a very long device name',
          displayFeatures: features,
          scale: scale,
          reduceMotion: true,
          onDisconnect: () {},
        ),
      );
      await tester.pumpAndSettle();
    }

    await pump();
    final video = find.byKey(_videoKey);
    final element = tester.element(video);
    final toggle = find.byTooltip('Show session controls');
    await tester.drag(toggle, const Offset(-850, 200));
    await tester.pump();
    expect(tester.getCenter(toggle).dx, closeTo(44, 1));
    final originalHeight =
        (tester.getCenter(toggle).dy - 44) / (size.height - 88);
    size = const Size(820, 360);
    await tester.binding.setSurfaceSize(size);
    await pump(
      scale: 2,
      features: const [
        ui.DisplayFeature(
          bounds: Rect.fromLTWH(390, 0, 20, 360),
          type: ui.DisplayFeatureType.hinge,
          state: ui.DisplayFeatureState.postureFlat,
        ),
      ],
    );
    expect(tester.element(video), same(element));
    expect(toggle, findsOneWidget);
    expect(tester.getTopLeft(video).dx, greaterThanOrEqualTo(410));
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    final disconnect = find.widgetWithText(FilledButton, 'Disconnect');
    final panelScroll = find.descendant(
      of: find.byType(ListView),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(disconnect, 80, scrollable: panelScroll);
    await tester.pumpAndSettle();
    expect(disconnect.hitTestable(), findsOneWidget);
    expect(
      tester.widget<FilledButton>(disconnect).style!.animationDuration,
      Duration.zero,
    );
    final close = find.byTooltip('Close session controls');
    await tester.scrollUntilVisible(close, -80, scrollable: panelScroll);
    await tester.pumpAndSettle();
    await tester.tap(close);
    await tester.pumpAndSettle();
    size = const Size(1040, 720);
    await tester.binding.setSurfaceSize(size);
    await pump();
    expect(tester.element(video), same(element));
    expect(tester.getCenter(toggle).dx, closeTo(44, 1));
    expect(
      tester.getCenter(toggle).dy,
      closeTo(44 + originalHeight * (size.height - 88), 1),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Viewer allocates the stage outside controls at every breakpoint',
    (tester) async {
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final stage = find.byKey(_videoKey);
      final controls = find.byType(ListView);
      var updateAddress = 0;
      Element? stream;
      for (final (size, scale, wide) in [
        (const Size(839, 280), 1.0, false),
        (const Size(840, 279), 1.0, false),
        (const Size(840, 280), 1.3, true),
        (const Size(840, 280), 1.31, false),
        (const Size(310, 620), 2.0, false),
      ]) {
        await tester.binding.setSurfaceSize(size);
        await tester.pumpWidget(
          _fixture(
            size: size,
            state: ReceiverState.reconnecting,
            device: 'Studio workstation with a long device name',
            scale: scale,
            transport: LinkTransport.usb,
            onUpdateUsbAddress: () => updateAddress++,
            onDisconnect: () {},
          ),
        );
        await tester.pumpAndSettle();
        stream ??= tester.element(stage);
        expect(tester.element(stage), same(stream));
        expect(
          tester.getRect(stage).overlaps(tester.getRect(controls)),
          isFalse,
        );
        if (wide) {
          expect(tester.getSize(controls).width, 328);
          expect(tester.getTopRight(stage).dx, tester.getTopLeft(controls).dx);
        } else {
          expect(
            tester.getBottomLeft(stage).dy,
            tester.getTopLeft(controls).dy,
          );
        }
        expect(find.text('Reconnect the USB cable.'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
      final address = find.widgetWithText(CloudButton, 'Update USB address');
      final scroll = find.descendant(
        of: controls,
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(address, 80, scrollable: scroll);
      await tester.pumpAndSettle();
      await tester.tap(address);
      expect(
        tester.widget<CloudButton>(address).variant,
        CloudButtonVariant.viewer,
      );
      expect(updateAddress, 1);
    },
  );

  for (final size in [const Size(390, 780), const Size(1040, 620)]) {
    testWidgets('Viewer window flags and recovery controls at $size', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      const channel = MethodChannel('aedux/viewer_window');
      final calls = <Object?>[];
      final keepScreenOnCalls = <Object?>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'setImmersive':
            calls.add(call.arguments);
          case 'setKeepScreenOn':
            keepScreenOnCalls.add(call.arguments);
          default:
            fail('Unexpected viewer window method ${call.method}');
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      Future<void> render(ReceiverState state) async {
        await tester.pumpWidget(
          _fixture(size: size, state: state, onDisconnect: () {}),
        );
        await tester.pumpAndSettle();
      }

      final show = find.byTooltip('Show session controls');
      final close = find.byTooltip('Close session controls');
      await render(ReceiverState.connecting);
      expect(calls, isEmpty);
      expect(keepScreenOnCalls, isEmpty);
      expect(close, findsOneWidget);
      await render(ReceiverState.connected);
      expect(calls, [true]);
      expect(keepScreenOnCalls, [true]);
      expect(show, findsOneWidget);
      expect(close, findsNothing);

      await render(ReceiverState.reconnecting);
      expect(show, findsOneWidget);
      await tester.tap(show);
      await tester.pumpAndSettle();
      expect(close, findsOneWidget);
      await render(ReceiverState.reconnecting);
      expect(close, findsOneWidget);
      await render(ReceiverState.connected);
      expect(keepScreenOnCalls, [true]);
      expect(show, findsOneWidget);
      expect(close, findsNothing);

      await render(ReceiverState.failed);
      expect(keepScreenOnCalls, [true, false]);
      expect(close, findsOneWidget);
      expect(show, findsNothing);
      expect(find.text('Back to connections').hitTestable(), findsOneWidget);
      await render(ReceiverState.connecting);
      expect(keepScreenOnCalls, [true, false]);
      await render(ReceiverState.connected);
      expect(keepScreenOnCalls, [true, false, true]);
      expect(show, findsOneWidget);
      expect(find.text('Disconnect'), findsNothing);
      expect(calls, [true]);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(calls, [true, false]);
      expect(keepScreenOnCalls, [true, false, true, false]);

      await render(ReceiverState.connected);
      expect(keepScreenOnCalls, [true, false, true, false, true]);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(keepScreenOnCalls, [true, false, true, false, true, false]);
    });
  }

  testWidgets('Disconnect cancels approved startup still waiting for cleanup', (
    tester,
  ) async {
    final session = ReceiverSession(clientFor: (_) => _ClosedSessionClient())
      ..state = ReceiverState.failed;
    addTearDown(session.dispose);
    final states = <ReceiverState>[];
    session.addListener(() => states.add(session.state));
    final opening = session.connect(
      ApprovedConnection(
        HostAddress('192.0.2.1', 'a' * 64),
        'Studio Mac',
        randomToken(),
      ),
      randomToken(),
      readDisplaySize: () => null,
    );
    expect(session.state, ReceiverState.connecting);
    await session.disconnect();
    await opening;
    expect(states, [ReceiverState.connecting, ReceiverState.idle]);
  });

  testWidgets(
    'Performance HUD stays touch-transparent and clears on reconnect',
    (tester) async {
      const size = Size(450, 780);
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      const channel = MethodChannel('aedux/viewer_window');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        return call.method == 'hudInsets' ? [0.0, 32.0, 0.0, 0.0] : null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final readings = ValueNotifier<ReceiverPerformance>(
        emptyReceiverPerformance,
      );
      addTearDown(readings.dispose);
      final changes = <bool>[];
      var videoTouches = 0;
      var videoBuilds = 0;
      final stream = Builder(
        key: _videoKey,
        builder: (context) {
          videoBuilds++;
          return Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: (_) => videoTouches++,
            child: const _SyntheticDesktop(),
          );
        },
      );
      Future<void> render(ReceiverState state) async {
        await tester.pumpWidget(
          _fixture(
            size: size,
            state: state,
            onDisconnect: () {},
            padding: const EdgeInsets.only(top: 24),
            performance: readings,
            onPerformanceHudChanged: changes.add,
            stream: stream,
          ),
        );
        await tester.pumpAndSettle();
      }

      final hud = find.byKey(const ValueKey('performance-hud'));
      final video = find.byKey(_videoKey);
      final show = find.byTooltip('Show session controls');
      final close = find.byTooltip('Close session controls');
      final toggle = find.byType(SwitchListTile);
      await render(ReceiverState.connected);
      final fullSize = tester.getSize(video);
      expect(hud, findsNothing);

      await tester.tap(show);
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Performance HUD'), findsOneWidget);
      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(
        tester
            .getSemantics(toggle)
            .getSemanticsData()
            .flagsCollection
            .isToggled
            .toBoolOrNull(),
        isTrue,
      );
      expect(changes, [true]);
      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(hud), const Offset(12, 44));
      expect(tester.getSize(video), fullSize);
      final buildsBeforeStats = videoBuilds;
      readings.value = (fps: 59.9, rendered: false, rttMs: 12.4);
      await tester.pump();
      expect(find.text('Decoded FPS'), findsOneWidget);
      expect(find.text('59.9'), findsOneWidget);
      expect(find.text('12.4 ms'), findsOneWidget);
      expect(videoBuilds, buildsBeforeStats);
      await tester.tapAt(tester.getCenter(hud));
      expect(videoTouches, 1);

      await render(ReceiverState.reconnecting);
      expect(find.text('59.9'), findsNothing);
      expect(find.text('—'), findsNWidgets(2));
      readings.value = emptyReceiverPerformance;
      await render(ReceiverState.connected);
      await tester.tap(show);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(hud, findsNothing);
      expect(changes, [true, false]);
    },
  );

  testWidgets(
    'HUD avoids the moving button, the panel, and landscape insets',
    variant: TargetPlatformVariant({TargetPlatform.iOS}),
    (tester) async {
      var size = const Size(1040, 460);
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      Future<void> render({double scale = 1}) async {
        await tester.binding.setSurfaceSize(size);
        await tester.pumpWidget(
          _fixture(
            size: size,
            state: ReceiverState.connected,
            padding: const EdgeInsets.only(left: 42),
            scale: scale,
            reduceMotion: true,
            onDisconnect: () {},
          ),
        );
        await tester.pumpAndSettle();
      }

      await render();
      final show = find.byTooltip('Show session controls');
      final close = find.byTooltip('Close session controls');
      final hud = find.byKey(const ValueKey('performance-hud'));
      await tester.tap(show);
      await tester.pumpAndSettle();
      await tester.tap(find.byType(SwitchListTile));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(hud), const Offset(54, 12));
      expect(tester.getRect(hud).overlaps(tester.getRect(close)), isFalse);
      await tester.tap(close);
      await tester.pumpAndSettle();

      final gesture = await tester.startGesture(tester.getCenter(show));
      await gesture.moveBy(const Offset(-20, 0));
      await gesture.moveBy(const Offset(-980, 0));
      await tester.pump();
      expect(tester.getTopRight(hud).dx, closeTo(size.width - 12, .01));
      expect(tester.getRect(hud).overlaps(tester.getRect(show)), isFalse);
      await gesture.up();
      await tester.pumpAndSettle();

      final hudWidth = tester.getSize(hud).width;
      size = Size(hudWidth + 42 + 40, 570);
      await render();
      expect(hud, findsNothing);
      expect(find.bySemanticsLabel('Network RTT'), findsNothing);
      await tester.drag(show, const Offset(0, 160));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(hud), const Offset(54, 12));

      await render(scale: 2);
      expect(hud, findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('HUD prefers a corner wholly inside the letterbox', (
    tester,
  ) async {
    const size = Size(1040, 460);
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const channel = MethodChannel('aedux/viewer_window');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      return call.method == 'hudInsets' ? [200.0, 0.0, 0.0, 0.0] : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final aspectRatio = ValueNotifier<double?>(3);
    addTearDown(aspectRatio.dispose);
    await tester.pumpWidget(
      _fixture(
        size: size,
        state: ReceiverState.connected,
        onDisconnect: () {},
        videoAspectRatio: aspectRatio,
        reduceMotion: true,
      ),
    );
    final show = find.byTooltip('Show session controls');
    final close = find.byTooltip('Close session controls');
    final hud = find.byKey(const ValueKey('performance-hud'));
    await tester.drag(show, const Offset(0, 160));
    await tester.pumpAndSettle();
    await tester.tap(show);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(SwitchListTile));
    await tester.pumpAndSettle();
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(hud), const Offset(212, 12));
    aspectRatio.value = .6;
    await tester.pump();
    expect(tester.getTopRight(hud), const Offset(1028, 12));
  });
}

Future<void> _loadFont(String family, String path) {
  final loader = FontLoader(family)
    ..addFont(File(path).readAsBytes().then(ByteData.sublistView));
  return loader.load();
}

Widget _fixture({
  required Size size,
  required ReceiverState state,
  required VoidCallback onDisconnect,
  GlobalKey? preview,
  String device = 'Studio Mac',
  List<ui.DisplayFeature> displayFeatures = const [],
  double scale = 1,
  bool reduceMotion = false,
  LinkTransport transport = LinkTransport.lan,
  VoidCallback? onUpdateUsbAddress,
  EdgeInsets padding = EdgeInsets.zero,
  ValueListenable<ReceiverPerformance>? performance,
  ValueChanged<bool>? onPerformanceHudChanged,
  ValueListenable<double?>? videoAspectRatio,
  Widget? stream,
}) {
  final theme = aeduxTheme();
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: _previewFont.isEmpty
        ? theme
        : theme.copyWith(
            textTheme: theme.textTheme.apply(fontFamily: 'ViewerPreview'),
          ),
    home: MediaQuery(
      data: MediaQueryData(
        size: size,
        padding: padding,
        viewPadding: padding,
        displayFeatures: displayFeatures,
        textScaler: TextScaler.linear(scale),
        disableAnimations: reduceMotion,
      ),
      child: RepaintBoundary(
        key: preview,
        child: SessionViewer(
          device: device,
          state: state,
          transport: transport,
          onUpdateUsbAddress: onUpdateUsbAddress,
          onDisconnect: onDisconnect,
          performance: performance,
          onPerformanceHudChanged: onPerformanceHudChanged,
          videoAspectRatio: videoAspectRatio,
          stream: stream ?? const _SyntheticDesktop(key: _videoKey),
        ),
      ),
    ),
  );
}

class _SyntheticDesktop extends StatelessWidget {
  const _SyntheticDesktop({super.key});

  @override
  Widget build(BuildContext context) => MediaQuery.withNoTextScaling(
    child: const FittedBox(
      fit: BoxFit.contain,
      child: SizedBox(
        width: 640,
        height: 360,
        child: ColoredBox(
          color: Color(0xff373b42),
          child: Padding(
            padding: EdgeInsets.all(44),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Color(0xfff7f7f7),
                borderRadius: BorderRadius.all(Radius.circular(12)),
              ),
              child: Padding(
                padding: EdgeInsets.all(28),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Notes',
                      style: TextStyle(color: charcoal, fontSize: 22),
                    ),
                    SizedBox(height: 12),
                    Divider(),
                    SizedBox(height: 18),
                    Text(
                      'Workspace',
                      style: TextStyle(color: charcoal, fontSize: 38),
                    ),
                    SizedBox(height: 20),
                    SizedBox(width: 270, child: Divider()),
                    SizedBox(height: 14),
                    SizedBox(width: 200, child: Divider()),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class _ClosedSessionClient extends Fake implements LocalClient {
  @override
  Future<Json> post(
    String path,
    Json data, {
    String? token,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    expect(path, '/session/end');
    return {};
  }

  @override
  void close() {}
}
