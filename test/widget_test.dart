import 'dart:async';
import 'dart:io';
import 'dart:ui' show DisplayFeature, DisplayFeatureType, DisplayFeatureState;

import 'package:aedux/platform/desktop_capture.dart';
import 'package:aedux/platform/receiver_device_name.dart';
import 'package:aedux/session/display_size.dart';
import 'package:aedux/session/host_service.dart';
import 'package:aedux/session/local_link.dart';
import 'package:aedux/session/receiver_controller.dart';
import 'package:aedux/session/receiver_saved_hosts.dart';
import 'package:aedux/ui/adaptive_form.dart';
import 'package:aedux/ui/display_panes.dart' show viewerDisplaySize;
import 'package:aedux/ui/host_page.dart';
import 'package:aedux/ui/receiver_page.dart';
import 'package:aedux/ui/receiver_pairing.dart';
import 'package:aedux/ui/shared.dart';
import 'package:aedux/ui/viewer.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _NicknameTestStore extends LocalStore {
  _NicknameTestStore() : super(Directory.systemTemp);

  bool rejectSave = false;

  @override
  Future<void> write(String name, Json json) async {
    if (rejectSave) throw const FileSystemException('Test write failure');
  }
}

class ResolutionTestHost extends HostService {
  ResolutionTestHost(LocalStore store, HostIdentity identity)
    : super(store, identity, DesktopCapture(), 'Test computer');

  bool active = true;
  bool applying = false;
  DisplaySize? extendSize;
  StreamResolution selected = StreamResolution.p1080;
  final phones = <String, String>{};
  PairRequest? request;
  bool hasCode = true;
  bool? decision;

  void update() => notifyListeners();

  @override
  bool get listening => true;
  @override
  StreamResolution get resolution => selected;
  @override
  StreamResolution get savedResolution => selected;
  @override
  bool get supportsExtendQuality => true;
  @override
  Map<String, String> get paired => phones;
  @override
  PairRequest? get pairing => request;
  @override
  String? get code => hasCode ? '123456' : null;
  @override
  PairInvite? invite(
    String? address, {
    LinkTransport transport = LinkTransport.lan,
  }) => !hasCode || address == null
      ? null
      : PairInvite(HostAddress(address, 'a' * 64, transport: transport), code!);

  @override
  Future<void> approve(bool approved) async {
    decision = approved;
    if (approved) {
      request!.token = 'test';
    } else {
      request!.denied = true;
    }
    request = null;
    notifyListeners();
  }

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
  test('App text roles use the bundled IBM Plex Sans weights', () {
    final theme = aeduxTheme();
    final text = theme.textTheme;
    final roles = [
      (text.headlineLarge, FontWeight.w500),
      (text.headlineMedium, FontWeight.w500),
      (theme.dialogTheme.titleTextStyle, FontWeight.w500),
      (text.titleLarge, FontWeight.w500),
      (text.titleMedium, FontWeight.w400),
      (text.labelLarge, FontWeight.w400),
      (text.bodyLarge, FontWeight.w400),
      (text.bodyMedium, FontWeight.w400),
      (text.bodySmall, FontWeight.w400),
    ];
    for (final (style, weight) in roles) {
      expect(style?.fontFamily, 'IBM Plex Sans');
      expect(style?.fontWeight, weight);
    }
  });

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
      expect(find.text('Displays'), findsOneWidget);
      expect(find.text('720p · Smooth'), findsOneWidget);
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

  testWidgets(
    'Host reflows setup, preserves quality disclosure, and handles pairing',
    (tester) async {
      final host = (await tester.runAsync(() async {
        final directory = await Directory.systemTemp.createTemp(
          'aedux-host-layout-',
        );
        addTearDown(() => directory.delete(recursive: true));
        final store = LocalStore(directory);
        return ResolutionTestHost(store, await HostIdentity.load(store))
          ..active = false
          ..addresses = ['192.0.2.1'];
      }))!;
      addTearDown(host.dispose);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(711, 820);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(theme: aeduxTheme(), home: HostPage(host)),
      );

      final pairing = find.widgetWithText(CloudButton, 'Pair with QR code');
      final displays = find.text('Displays');
      final quality = find.text('Stream quality');
      expect(
        tester.widget<CloudButton>(pairing).variant,
        CloudButtonVariant.primary,
      );
      expect(
        tester.getTopLeft(displays).dx,
        closeTo(tester.getTopLeft(pairing).dx + 16, 1),
      );
      expect(
        tester.getTopLeft(displays).dy,
        greaterThan(tester.getBottomLeft(pairing).dy),
      );
      expect(find.text('1080p · Smooth'), findsOneWidget);
      expect(find.text('Mirror stream resolution'), findsNothing);
      await tester.ensureVisible(quality);
      await tester.tap(quality);
      await tester.pumpAndSettle();
      expect(find.text('Mirror stream resolution'), findsOneWidget);
      final qualityFocus = await _focusControl(
        tester,
        find.byType(ExpansionTile),
      );

      tester.view.physicalSize = const Size(712, 820);
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(displays).dx,
        greaterThan(tester.getTopRight(pairing).dx),
      );
      expect(find.text('Mirror stream resolution'), findsOneWidget);
      expect(FocusManager.instance.primaryFocus, same(qualityFocus));
      final refresh = find.byWidgetPredicate(
        (widget) => widget is IconButton && widget.tooltip == 'Refresh USB',
      );
      expect(tester.getSize(refresh), const Size.square(48));
      expect(
        tester.widget<IconButton>(refresh).style!.iconSize!.resolve({}),
        18,
      );
      final semantics = tester.ensureSemantics();
      try {
        expect(find.bySemanticsLabel('Refresh USB'), findsOneWidget);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      } finally {
        semantics.dispose();
      }

      await tester.tap(pairing);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Show pairing code'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Copy pairing code'), findsOneWidget);
      expect(find.text('Expires after 3 minutes.'), findsOneWidget);
      final code = host.invite('192.0.2.1')!.manualCode;
      String? clipboard;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = call.arguments['text'] as String;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await tester.tap(find.byTooltip('Copy pairing code'));
      await tester.pumpAndSettle();
      expect(clipboard, code);

      for (final approve in [false, true]) {
        host.request = PairRequest('Pixel 9', DateTime(2035));
        host.hasCode = false;
        host.update();
        await tester.pumpAndSettle();
        expect(find.text('Pair with Pixel 9?').hitTestable(), findsOneWidget);
        expect(
          find.text('This phone can connect as a display.').hitTestable(),
          findsOneWidget,
        );
        await tester.tap(
          find.text(approve ? 'Approve' : 'Decline').hitTestable(),
        );
        await tester.pumpAndSettle();
        expect(host.decision, approve);
      }
      await tester.tap(find.byTooltip('Close'));
      host.phones['pixel'] = 'Pixel 9';
      host.update();
      await tester.pumpAndSettle();
      expect(
        tester.widget<CloudButton>(pairing).variant,
        CloudButtonVariant.secondary,
      );
      expect(find.text('On your phone, choose Test computer.'), findsOneWidget);
      final settingsPane = find.byKey(const PageStorageKey('host-settings'));
      await tester.drag(settingsPane, const Offset(0, -400));
      await tester.pumpAndSettle();
      final settingsScroll = find.descendant(
        of: settingsPane,
        matching: find.byType(Scrollable),
      );
      final offset = tester
          .state<ScrollableState>(settingsScroll)
          .position
          .pixels;
      expect(offset, greaterThan(0));

      host.active = true;
      host.update();
      await tester.pumpAndSettle();
      expect(find.text('Session active'), findsOneWidget);
      host.active = false;
      host.update();
      await tester.pumpAndSettle();
      expect(
        tester.state<ScrollableState>(settingsScroll).position.pixels,
        offset,
      );
      expect(find.text('Mirror stream resolution'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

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
    for (final field in ['Computer address', 'Full pairing code']) {
      await tester.ensureVisible(find.text(field));
      expect(find.text(field), findsOneWidget);
    }
    final submit = find.text('Request pairing');
    await tester.ensureVisible(submit);
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(
      find.text('Enter the IPv4 address shown on the computer.'),
      findsOneWidget,
    );
    final address = find.byType(TextField).first;
    await tester.ensureVisible(address);
    await tester.enterText(address, '192.0.2.1');
    await tester.ensureVisible(submit);
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(find.text('Phone name'), findsNothing);
    final error = find.text(
      'Enter the full pairing code shown on the computer.',
    );
    await tester.ensureVisible(error);
    expect(error, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('QR starts pairing and cancel stops a pending name lookup', (
    tester,
  ) async {
    const channel = MethodChannel('aedux/device_info');
    final lookup = Completer<String>();
    final messenger = tester.binding.defaultBinaryMessenger;
    var nameRequests = 0;
    messenger.setMockMethodCallHandler(channel, (call) {
      expect(call.method, 'deviceName');
      nameRequests++;
      return lookup.future;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final controller = ReceiverController(LocalStore(Directory.systemTemp));
    addTearDown(controller.dispose);
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        theme: aeduxTheme(),
        home: ReceiverPage(controller),
      ),
    );
    await tester.tap(find.text('Scan pairing code'));
    await tester.pumpAndSettle();
    navigator.currentState!.pop<ScanResult>((
      invite: PairInvite(HostAddress('192.0.2.1', 'a' * 64), '123456'),
    ));
    await tester.pumpAndSettle();
    expect(nameRequests, 1);
    expect(find.text('Approve on your computer'), findsOneWidget);
    expect(find.text('Phone name'), findsNothing);

    await tester.tap(find.text('Cancel'));
    lookup.complete('Test phone');
    await tester.pumpAndSettle();
    expect(find.text('Choose a computer'), findsOneWidget);
    expect(controller.pairing, isFalse);
    expect(controller.message, isNull);
  });

  testWidgets(
    'Manual pairing keeps draft and focus through resize and a rejected code',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(528, 620);
      addTearDown(tester.view.reset);
      final trigger = FocusNode();
      addTearDown(trigger.dispose);
      var response = Completer<PairingOutcome>();
      final submitted = <PairInvite>[];
      var cancelled = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: aeduxTheme(),
          home: Scaffold(
            body: Builder(
              builder: (context) => CloudButton(
                focusNode: trigger,
                onPressed: () => showAdaptiveForm<void>(
                  context,
                  (_) => ReceiverPairingForm(
                    onRequest: (invite) {
                      submitted.add(invite);
                      return response.future;
                    },
                    onCancel: () => cancelled++,
                  ),
                ),
                child: const Text('Open form'),
              ),
            ),
          ),
        ),
      );
      trigger.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Close'), findsOneWidget);
      expect(tester.getSize(find.byType(SingleChildScrollView)).width, 480);

      final address = find.byType(TextField).first;
      final code = find.byType(TextField).last;
      String value(Finder field) =>
          tester.widget<TextField>(field).controller!.text;
      await tester.enterText(address, '192.0.2.1');
      await tester.enterText(code, 'AAAA-AAAA-AAAA-AAAA-123456');
      tester.widget<TextField>(code).controller!.selection =
          const TextSelection(baseOffset: 2, extentOffset: 6);
      final codeFocus = tester
          .widget<EditableText>(find.byType(EditableText).last)
          .focusNode;
      expect(codeFocus.hasFocus, isTrue);
      tester.view.viewInsets = const FakeViewPadding(bottom: 180);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Back'), findsOneWidget);
      expect(codeFocus.hasFocus, isTrue);
      expect(tester.getBottomLeft(code).dy, lessThanOrEqualTo(440));
      expect(
        tester.widget<TextField>(code).controller!.selection,
        const TextSelection(baseOffset: 2, extentOffset: 6),
      );
      tester.view.resetViewInsets();
      tester.view.physicalSize = const Size(527, 620);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Back'), findsOneWidget);
      tester.view.physicalSize = const Size(528, 620);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Close'), findsOneWidget);

      final submit = find.text('Request pairing');
      await tester.tap(submit);
      await tester.pumpAndSettle();
      expect(submitted, hasLength(1));
      expect(find.text('Approve on your computer'), findsOneWidget);
      response.complete((
        approved: false,
        failure: const PairingCodeException(
          'Pairing code is invalid or expired.',
          403,
        ),
      ));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(code).decoration!.errorText,
        contains('invalid or expired'),
      );
      expect(value(address), '192.0.2.1');
      expect(value(code), submitted.single.manualCode);

      response = Completer<PairingOutcome>();
      await tester.ensureVisible(submit);
      await tester.tap(submit);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      response.complete((approved: false, failure: null));
      await tester.pumpAndSettle();
      expect(cancelled, 1);
      expect(trigger.hasFocus, isTrue);

      response = Completer<PairingOutcome>();
      await tester.tap(find.text('Open form'));
      await tester.pumpAndSettle();
      await tester.enterText(address, '192.0.2.1');
      await tester.enterText(code, 'AAAA-AAAA-AAAA-AAAA-123456');
      await tester.tap(submit);
      response.complete((approved: true, failure: null));
      await tester.pumpAndSettle();
      expect(find.text('Enter pairing code'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Device name lookup trims and limits whole characters', (
    tester,
  ) async {
    const channel = MethodChannel('aedux/device_info');
    final messenger = tester.binding.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final prefix = 'a' * 79;
    messenger.setMockMethodCallHandler(channel, (_) async => '  $prefix👩‍🔬 ');
    expect(await readReceiverDeviceName(), prefix);
    messenger.setMockMethodCallHandler(channel, (_) async => ' ');
    expect(await readReceiverDeviceName(), 'Android phone');
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => throw PlatformException(code: 'test'),
    );
    expect(await readReceiverDeviceName(), 'Android phone');
  });

  testWidgets('USB address editor retains inline validation through reflow', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(600, 620);
    addTearDown(tester.view.reset);
    final receiver = ReceiverController(LocalStore(Directory.systemTemp))
      ..selected = PairedHost(
        HostAddress('192.0.2.1', 'a' * 64, transport: LinkTransport.usb),
        'Test computer',
        'test-token',
      )
      ..state = ReceiverState.reconnecting;
    addTearDown(receiver.dispose);
    await tester.pumpWidget(
      MaterialApp(theme: aeduxTheme(), home: ReceiverPage(receiver)),
    );
    await tester.tap(find.text('Update USB address'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Close'), findsOneWidget);
    final field = find.byType(TextField);
    await tester.enterText(field, '192.0.2.256');
    await tester.tap(find.text('Reconnect'));
    await tester.pumpAndSettle();
    final error = find.text('Enter the IPv4 address shown on the computer.');
    expect(error, findsOneWidget);

    tester.view.physicalSize = const Size(360, 620);
    await tester.pumpAndSettle();
    expect(find.byTooltip('Back'), findsOneWidget);
    expect(tester.widget<TextField>(field).controller!.text, '192.0.2.256');
    expect(error, findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(field, findsNothing);
    expect(receiver.selected!.host.address, '192.0.2.1');
    expect(receiver.state, ReceiverState.reconnecting);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Offline computer nickname can be retried, saved and cleared', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(310, 620);
    addTearDown(tester.view.reset);
    final store = _NicknameTestStore();
    final hosts = ReceiverSavedHosts(store);
    final controller = ReceiverController(store, hosts: hosts);
    addTearDown(controller.dispose);
    final computer = PairedHost(
      HostAddress('192.0.2.1', 'a' * 64),
      'Workstation',
      'test-token',
    );
    hosts.remember(computer);
    controller.selected = computer;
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

    Future<void> openEditor() async {
      final edit = find.text('Edit nickname');
      await tester.scrollUntilVisible(
        edit,
        100,
        scrollable: find
            .ancestor(
              of: find.byType(SliverList),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.ensureVisible(edit);
      await tester.pumpAndSettle();
      await tester.tap(edit);
      await tester.pumpAndSettle();
    }

    await openEditor();
    tester.view.viewInsets = const FakeViewPadding(bottom: 240);
    await tester.pumpAndSettle();
    final field = find.byType(TextField);
    final save = find.widgetWithText(FilledButton, 'Save');
    await tester.enterText(field, '  Studio  ');
    store.rejectSave = true;
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.text('Could not save the nickname.'), findsOneWidget);
    expect(controller.selected?.displayName, 'Workstation');
    expect(tester.takeException(), isNull);

    store.rejectSave = false;
    await tester.tap(save);
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(controller.selected?.displayName, 'Studio');
    final receiverScroll = find
        .ancestor(
          of: find.byType(SliverList),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(
      find.text('Studio'),
      -160,
      scrollable: receiverScroll,
    );
    await tester.pumpAndSettle();
    expect(find.text('Studio').hitTestable(), findsOneWidget);
    await openEditor();
    await tester.enterText(field, '');
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(controller.selected?.displayName, 'Workstation');
    await tester.scrollUntilVisible(
      find.text('Workstation'),
      -160,
      scrollable: receiverScroll,
    );
    await tester.pumpAndSettle();
    expect(find.text('Workstation').hitTestable(), findsOneWidget);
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

  testWidgets('Extend measures the viewer pane in physical pixels', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetDisplayFeatures);
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(1520, 1560);
    tester.view.displayFeatures = const [
      DisplayFeature(
        bounds: Rect.fromLTWH(370, 0, 20, 780),
        type: DisplayFeatureType.hinge,
        state: DisplayFeatureState.postureFlat,
      ),
    ];
    await tester.pumpWidget(Builder(builder: (_) => const SizedBox()));

    final context = tester.element(find.byType(SizedBox));
    expect(viewerDisplaySize(context).toString(), '740 × 1560');

    tester.view.resetDisplayFeatures();
    tester.view.physicalSize = const Size(2556, 1179);
    await tester.pump();
    expect(viewerDisplaySize(context).toString(), '2556 × 1179');

    tester.view.physicalSize = const Size(5120, 2880);
    await tester.pump();
    final capped = viewerDisplaySize(context)!;
    expect(
      capped.width * capped.height,
      lessThanOrEqualTo(DisplaySize.maxPixels),
    );
    expect(capped.width / capped.height, closeTo(16 / 9, 0.001));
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
      'Engineering workstation with a long name for the conference room display',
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
    final connectFocus = await _focusControl(
      tester,
      find.widgetWithText(CloudButton, 'Connect'),
    );

    tester.view.physicalSize = const Size(390, 760);
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(connect).dy,
      greaterThan(tester.getTopLeft(paired).dy),
    );
    expect(controller.selected, same(computer));
    expect(FocusManager.instance.primaryFocus, same(connectFocus));
    final settings = find.byKey(const PageStorageKey('receiver-settings'));
    final computers = find.byKey(const PageStorageKey('receiver-computers'));
    for (final (size, paneWidth) in [
      (const Size(599, 760), null),
      (const Size(600, 479), null),
      (const Size(600, 480), 264.0),
      (const Size(839, 760), 383.5),
      (const Size(840, 760), 307.2),
    ]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      if (paneWidth == null) {
        expect(settings, findsNothing);
      } else {
        expect(tester.getSize(settings).width, closeTo(paneWidth, 0.1));
        expect(tester.getTopLeft(settings).dy, tester.getTopLeft(computers).dy);
        expect(
          tester.getTopLeft(connect).dx,
          greaterThan(tester.getTopLeft(paired).dx),
        );
      }
      expect(controller.selected, same(computer));
    }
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

Future<FocusNode> _focusControl(WidgetTester tester, Finder control) async {
  final widget = tester.element(control);
  for (var step = 0; step < 20; step++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    final focus = FocusManager.instance.primaryFocus;
    var inside = false;
    focus?.context?.visitAncestorElements((element) {
      inside = element == widget;
      return !inside;
    });
    if (inside) return focus!;
  }
  throw StateError('Could not reach $control by keyboard.');
}
