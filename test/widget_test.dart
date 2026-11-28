import 'dart:async';
import 'dart:io';
import 'dart:ui' show DisplayFeature, DisplayFeatureType, DisplayFeatureState;

import 'package:aedux/platform/desktop_capture.dart';
import 'package:aedux/platform/receiver_device_name.dart';
import 'package:aedux/platform/usb_tether.dart';
import 'package:aedux/session/display_size.dart';
import 'package:aedux/session/host_service.dart';
import 'package:aedux/session/local_link.dart';
import 'package:aedux/session/receiver_controller.dart';
import 'package:aedux/session/receiver_session.dart';
import 'package:aedux/ui/display_panes.dart' show viewerDisplaySizeReader;
import 'package:aedux/ui/host_page.dart';
import 'package:aedux/ui/receiver_page.dart';
import 'package:aedux/ui/shared.dart';
import 'package:aedux/ui/viewer.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

class ResolutionTestHost extends HostService {
  ResolutionTestHost(LocalStore store, HostIdentity identity, {super.usb})
    : super(store, identity, DesktopCapture(), 'Test computer') {
    canExtend = true;
    addresses = ['192.0.2.1'];
  }

  bool active = true;
  bool applying = false;
  ExtendDisplay? extendDisplay;
  StreamResolution selected = StreamResolution.p1080;

  @override
  ConnectionPrompt? connectionPrompt;
  @override
  LinkTransport? inviteTransport;
  @override
  String? connectionMessage;

  final _inviteSecret = randomToken();
  bool? decision;
  Future<void>? issueQrGate;
  Future<bool>? generationResult;
  int qrRequests = 0;
  int decisionRequests = 0;

  void update() => notifyListeners();

  @override
  bool get listening => true;
  @override
  StreamResolution get extendQuality => selected;
  @override
  StreamResolution get savedExtendQuality => selected;
  @override
  bool get supportsExtendQuality => true;
  @override
  bool get connectionPending => connectionPrompt != null;

  @override
  ConnectionInvite? invite(String? address, LinkTransport transport) =>
      address == null || inviteTransport != transport
      ? null
      : ConnectionInvite(
          HostAddress(address, identity.pin, transport: transport),
          _inviteSecret,
        );

  @override
  Future<void> showConnectionQr(LinkTransport transport) async {
    qrRequests++;
    if (issueQrGate case final gate?) await gate;
    inviteTransport = transport;
    update();
  }

  @override
  void closeConnectionQr(LinkTransport transport) {
    inviteTransport = null;
    update();
  }

  @override
  Future<void> decideConnection(ConnectionPrompt prompt, bool approved) async {
    decisionRequests++;
    if (approved && prompt.generateQr) {
      if (generationResult case final result?) {
        final succeeded = await result;
        if (connectionPrompt != prompt) return;
        if (!succeeded) {
          error = 'Could not read the computer’s network address.';
          update();
          return;
        }
      }
      inviteTransport = prompt.transport;
    }
    error = null;
    decision = approved;
    connectionPrompt = null;
    update();
  }

  @override
  bool get updatingExtendQuality => applying;
  @override
  String? get connectedDevice => active ? 'Test phone' : null;
  @override
  ExtendDisplay? get activeExtendDisplay => active ? extendDisplay : null;

  @override
  Future<void> selectExtendQuality(StreamResolution resolution) async {
    selected = resolution;
    applying = true;
    update();
  }

  @override
  Future<void> endSession() async {
    applying = false;
    active = false;
    update();
  }
}

class _TestUsbTether extends UsbTether {
  _TestUsbTether() {
    selectedId = 'usb';
    adapters = const [UsbAdapter('usb', 'Tether', '192.0.2.2', 1)];
  }

  @override
  String get address => '192.0.2.2';
}

class _WindowsSetupHost extends ResolutionTestHost {
  _WindowsSetupHost(super.store, super.identity) {
    active = false;
    canExtend = false;
    windowsExtendStatus = WindowsExtendStatus.setupRequired;
  }

  @override
  bool get supportsWindowsExtendSetup => true;

  @override
  bool get supportsExtendQuality => false;

  final finishSetup = Completer<void>();

  @override
  Future<void> setupExtend() async {
    settingUpExtend = true;
    update();
    await finishSetup.future;
    settingUpExtend = false;
    windowsExtendStatus = WindowsExtendStatus.restartRequired;
    update();
  }
}

class _StartupRetryHost extends ResolutionTestHost {
  _StartupRetryHost(super.store, super.identity) {
    active = false;
    error = 'Could not start the local host.';
  }

  bool ready = false;

  @override
  bool get listening => ready;

  @override
  Future<void> start({bool loopbackOnly = false}) async {
    ready = true;
    error = null;
    update();
  }
}

class _Client extends Fake implements LocalClient {
  final calls = <(String, Json)>[];
  String next = 'waiting';
  Completer<Json>? submission;

  @override
  Future<Json> post(
    String path,
    Json data, {
    String? token,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    calls.add((path, data));
    if (path == '/connection/request' && submission != null) {
      return submission!.future;
    }
    if (path != '/connection/status') return {};
    return {
      'state': next,
      if (next == 'approved') ...{
        'name': 'Test computer',
        'token': randomToken(),
      },
    };
  }

  @override
  void close() {}
}

class _Session extends ReceiverSession {
  String? connectedId;
  @override
  HostAddress? endpoint;

  @override
  Future<void> connect(
    ApprovedConnection host,
    String id, {
    required DisplaySize? Function() readDisplaySize,
  }) async {
    connectedId = id;
    endpoint = host.host;
    state = ReceiverState.connecting;
    notifyListeners();
  }
}

void main() {
  testWidgets('Windows Extend setup and restart guidance fit at 200% text', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 650);
    addTearDown(tester.view.reset);
    final store = LocalStore(Directory.systemTemp);
    final identity = (await tester.runAsync(() async {
      final directory = await Directory.systemTemp.createTemp('aedux-widget-');
      try {
        return await HostIdentity.load(LocalStore(directory));
      } finally {
        await directory.delete(recursive: true);
      }
    }))!;
    final host = _WindowsSetupHost(store, identity);
    addTearDown(host.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: aeduxTheme(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(2)),
          child: child!,
        ),
        home: HostPage(host),
      ),
    );

    final setup = find.widgetWithText(CloudButton, 'Set up Extend');
    await tester.ensureVisible(setup);
    await _focusControl(tester, setup);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('Setting up Extend…'), findsOneWidget);
    expect(tester.widget<CloudButton>(setup).onPressed, isNull);

    host.finishSetup.complete();
    await tester.pumpAndSettle();
    expect(
      find.text('Restart the PC to finish setting up Extend.'),
      findsOneWidget,
    );
    expect(find.text('Show connection QR'), findsNothing);

    host.windowsExtendStatus = WindowsExtendStatus.ready;
    host.canExtend = true;
    host.update();
    await tester.pumpAndSettle();
    expect(find.text('Show connection QR'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Host startup failure replaces progress and can be retried', (
    tester,
  ) async {
    final identity = (await tester.runAsync(() async {
      final directory = await Directory.systemTemp.createTemp('aedux-startup-');
      try {
        return await HostIdentity.load(LocalStore(directory));
      } finally {
        await directory.delete(recursive: true);
      }
    }))!;
    final host = _StartupRetryHost(LocalStore(Directory.systemTemp), identity);
    addTearDown(host.dispose);

    await tester.pumpWidget(
      MaterialApp(theme: aeduxTheme(), home: HostPage(host)),
    );
    expect(find.text('Could not start the local host'), findsOneWidget);
    expect(find.text('Starting local host…'), findsNothing);
    await tester.tap(find.widgetWithText(CloudButton, 'Retry'));
    await tester.pumpAndSettle();
    expect(find.text('Show connection QR'), findsOneWidget);
    expect(find.text('Could not start the local host'), findsNothing);
  });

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
    'Host uses one quality dropdown during setup and an active session',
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
      host.extendDisplay = ExtendDisplay(
        DisplaySize.fromCapture(1920, 1080)!,
        videoLines: 1080,
      );
      tester.view.physicalSize = const Size(1200, 960);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(theme: aeduxTheme(), home: HostPage(host)),
      );

      final quality = find.byType(DropdownButton<StreamResolution>);
      expect(quality, findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Lower bandwidth (720p)').hitTestable());
      await tester.pumpAndSettle();
      expect(host.extendQuality, StreamResolution.p720);
      expect(find.text('Updating stream resolution…'), findsOneWidget);
      expect(
        tester.widget<DropdownButton<StreamResolution>>(quality).onChanged,
        isNull,
      );

      await tester.tap(find.text('Disconnect'));
      await tester.pumpAndSettle();
      expect(host.connectedDevice, isNull);
      expect(find.byType(ExpansionTile), findsNothing);
      expect(quality, findsOneWidget);
      expect(
        tester.widget<DropdownButton<StreamResolution>>(quality).value,
        StreamResolution.p720,
      );
      await _focusControl(tester, quality);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Native').hitTestable());
      await tester.pumpAndSettle();
      expect(host.extendQuality, StreamResolution.native);
    },
  );

  testWidgets('Host shows the applied Extend sizes without a custom picker', (
    tester,
  ) async {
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

    expect(find.text('Extend monitor size'), findsNothing);
    expect(find.text('Custom size'), findsNothing);

    host.extendDisplay = ExtendDisplay(
      DisplaySize.fromCapture(2160, 1856)!,
      videoLines: 1080,
    );
    host.active = true;
    host.update();
    await tester.pumpAndSettle();
    expect(find.text('Virtual monitor'), findsOneWidget);
    expect(find.text('2160 × 1856 px'), findsOneWidget);
    expect(find.text('Video target'), findsOneWidget);
    expect(find.text('1256 × 1080 px'), findsOneWidget);
  });

  testWidgets('Host QR and both approvals use dialogs at 200% text', (
    tester,
  ) async {
    final host = (await tester.runAsync(() async {
      final directory = await Directory.systemTemp.createTemp(
        'aedux-host-approval-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final store = LocalStore(directory);
      return ResolutionTestHost(store, await HostIdentity.load(store))
        ..active = false;
    }))!;
    addTearDown(host.dispose);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 650);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: aeduxTheme(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(2)),
          child: child!,
        ),
        home: HostPage(host),
      ),
    );
    final semantics = tester.ensureSemantics();
    final standalone = find.text('Show connection QR');
    await tester.ensureVisible(standalone);
    final standaloneButton = find.widgetWithText(
      FilledButton,
      'Show connection QR',
    );
    final standaloneFocus = await _focusControl(tester, standaloneButton);
    final issueGate = Completer<void>();
    host.issueQrGate = issueGate.future;
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(host.qrRequests, 1);
    issueGate.complete();
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsOneWidget);
    await tester.ensureVisible(find.byType(QrImageView));
    await tester.pumpAndSettle();
    final qrLabel = find.byWidgetPredicate(
      (widget) =>
          widget is Semantics && widget.properties.label == 'Connection QR',
    );
    expect(tester.getSemantics(qrLabel).label, 'Connection QR');
    semantics.dispose();
    await tester.tapAt(const Offset(4, 4));
    await tester.pump();
    expect(find.byType(Dialog), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    expect(host.inviteTransport, isNull);
    expect(standaloneFocus.hasPrimaryFocus, isTrue);

    final id = randomToken();
    const phone = 'Phone with a long name';
    host.connectionPrompt = (
      id: id,
      name: phone,
      transport: LinkTransport.lan,
      generateQr: true,
    );
    host.update();
    await tester.pumpAndSettle();
    final dialog = find.byType(Dialog);
    final nearbyRoute = ModalRoute.of(tester.element(dialog));
    expect(find.text('Generate a connection QR for $phone?'), findsOneWidget);
    expect(find.text('Approve'), findsNothing);
    final generate = find.widgetWithText(CloudButton, 'Generate QR');
    await tester.ensureVisible(generate);
    final failedGeneration = Completer<bool>();
    host.generationResult = failedGeneration.future;
    final generateAction = tester.widget<CloudButton>(generate).onPressed!;
    generateAction();
    generateAction();
    expect(host.decisionRequests, 1);
    await tester.pump();
    expect(find.text('Generating QR…'), findsOneWidget);
    failedGeneration.complete(false);
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: dialog,
        matching: find.text('Could not read the computer’s network address.'),
      ),
      findsOneWidget,
    );
    host.generationResult = null;
    await _focusControl(tester, generate);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byType(QrImageView), findsOneWidget);
    expect(ModalRoute.of(tester.element(dialog)), same(nearbyRoute));

    host.inviteTransport = null;
    host.connectionPrompt = (
      id: id,
      name: phone,
      transport: LinkTransport.lan,
      generateQr: false,
    );
    host.update();
    await tester.pumpAndSettle();
    expect(find.text('Start Extend with $phone?'), findsOneWidget);
    expect(find.text('Connection over Wi-Fi'), findsOneWidget);
    expect(find.text('Generate QR'), findsNothing);
    expect(ModalRoute.of(tester.element(dialog)), same(nearbyRoute));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(host.decision, isFalse);
    expect(dialog, findsNothing);
    expect(find.text('Paired devices'), findsNothing);
    expect(find.text('Mirror'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Host dismisses expired USB QR with reduced motion', (
    tester,
  ) async {
    final host = (await tester.runAsync(() async {
      final directory = await Directory.systemTemp.createTemp('aedux-usb-qr-');
      addTearDown(() => directory.delete(recursive: true));
      final store = LocalStore(directory);
      return ResolutionTestHost(
        store,
        await HostIdentity.load(store),
        usb: _TestUsbTether(),
      )..active = false;
    }))!;
    addTearDown(host.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: aeduxTheme(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: HostPage(host),
      ),
    );
    final showQr = find.text('Show USB connection QR');
    await tester.ensureVisible(showQr);
    await tester.tap(showQr);
    await tester.pumpAndSettle();
    final dialog = find.byType(Dialog);
    expect(dialog, findsOneWidget);
    final route = ModalRoute.of(tester.element(dialog))!;
    expect(route.transitionDuration, Duration.zero);
    expect(route.reverseTransitionDuration, Duration.zero);
    expect(host.inviteTransport, LinkTransport.usb);
    expect(find.text('Connect over USB'), findsOneWidget);
    expect(find.byType(QrImageView), findsOneWidget);

    host.inviteTransport = null;
    host.connectionMessage = 'Connection QR expired.';
    host.update();
    await tester.pumpAndSettle();
    expect(dialog, findsNothing);
    expect(find.text('Connection QR expired.'), findsOneWidget);
    expect(host.decisionRequests, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Connection scanner supports keyboard cancel at 200% text', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 650);
    addTearDown(tester.view.reset);
    final receiver = ReceiverController();
    addTearDown(receiver.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: aeduxTheme(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(2)),
          child: child!,
        ),
        home: ReceiverPage(receiver),
      ),
    );
    final scan = find.widgetWithText(CloudButton, 'Scan connection QR');
    await tester.scrollUntilVisible(
      scan,
      160,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(scan);
    await tester.pumpAndSettle();
    final cancel = find.widgetWithText(CloudButton, 'Cancel');
    await tester.scrollUntilVisible(
      cancel,
      160,
      scrollable: find.byType(Scrollable).first,
    );
    final semantics = tester.ensureSemantics();
    try {
      await tester.pumpAndSettle();
      expect(
        tester.getSemantics(find.text('Cancel')).label,
        contains('Cancel'),
      );
    } finally {
      semantics.dispose();
    }
    await _focusControl(tester, cancel);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byType(MobileScanner), findsNothing);
    expect(scan, findsOneWidget);
  });

  testWidgets('Nearby tap waits for QR then approval and starts Extend', (
    tester,
  ) async {
    const channel = MethodChannel('aedux/device_info');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => 'Test phone');
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final endpoint = HostAddress('192.0.2.2', 'a' * 64);
    final computer = DiscoveredHost(endpoint, 'Studio');
    final client = _Client();
    final session = _Session();
    final receiver = ReceiverController(
      openClient: (_) => client,
      session: session,
    )..nearby = [computer];
    addTearDown(receiver.dispose);
    await tester.pumpWidget(
      MaterialApp(theme: aeduxTheme(), home: ReceiverPage(receiver)),
    );
    await tester.tap(find.text('Studio'));
    await tester.pump();
    expect(find.text('Waiting for a connection QR'), findsOneWidget);
    final id = client.calls.first.$2['session'];
    expect(client.calls.first.$1, '/connection/qr');

    client.next = 'qrReady';
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('Scan QR'));
    await tester.pumpAndSettle();
    final scanner = tester.widget<MobileScanner>(find.byType(MobileScanner));
    void scan(HostAddress address) => scanner.onDetect!(
      BarcodeCapture(
        barcodes: [
          Barcode(rawValue: ConnectionInvite(address, randomToken()).qr),
        ],
      ),
    );
    scan(HostAddress('192.0.2.3', 'b' * 64));
    await tester.pump();
    expect(find.text('Scan the QR on the selected computer.'), findsOneWidget);
    expect(
      client.calls.where((call) => call.$1 == '/connection/request'),
      isEmpty,
    );

    client.next = 'waiting';
    scan(endpoint);
    await tester.pumpAndSettle();
    expect(find.text('Approve on your computer'), findsOneWidget);
    expect(session.connectedId, isNull);
    expect(
      client.calls
          .firstWhere((call) => call.$1 == '/connection/request')
          .$2['session'],
      id,
    );
    client.next = 'approved';
    await tester.pump(const Duration(seconds: 1));
    expect(session.connectedId, id);
    expect(find.text('Connecting…'), findsOneWidget);
  });

  testWidgets(
    'Cancel during QR submission clears the host request after submission',
    (tester) async {
      const channel = MethodChannel('aedux/device_info');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) async => 'Test phone');
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final endpoint = HostAddress('192.0.2.2', 'a' * 64);
      final client = _Client()..submission = Completer<Json>();
      final receiver = ReceiverController(openClient: (_) => client);
      addTearDown(receiver.dispose);
      await tester.pumpWidget(
        MaterialApp(theme: aeduxTheme(), home: ReceiverPage(receiver)),
      );
      await tester.tap(find.text('Scan connection QR'));
      await tester.pumpAndSettle();
      tester.widget<MobileScanner>(find.byType(MobileScanner)).onDetect!(
        BarcodeCapture(
          barcodes: [
            Barcode(rawValue: ConnectionInvite(endpoint, randomToken()).qr),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Approve on your computer'), findsOneWidget);
      expect(client.calls.single.$1, '/connection/request');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Choose a computer'), findsOneWidget);
      client.submission!.complete({});
      await tester.pump();
      expect(client.calls.last.$1, '/connection/cancel');
      expect(client.calls.last.$2['session'], client.calls.first.$2['session']);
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
    final session = _Session()
      ..endpoint = HostAddress(
        '192.0.2.1',
        'a' * 64,
        transport: LinkTransport.usb,
      )
      ..transport = LinkTransport.usb
      ..state = ReceiverState.reconnecting;
    final receiver = ReceiverController(session: session);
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
    expect(receiver.activeHost!.address, '192.0.2.1');
    expect(receiver.state, ReceiverState.reconnecting);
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

    final readSize = viewerDisplaySizeReader(
      tester.element(find.byType(SizedBox)),
    );
    expect(readSize().toString(), '740 × 1560');

    tester.view.resetDisplayFeatures();
    tester.view.physicalSize = const Size(2556, 1179);
    await tester.pump();
    expect(readSize().toString(), '2556 × 1179');

    tester.view.physicalSize = const Size(5120, 2880);
    await tester.pump();
    expect(readSize().toString(), '5120 × 2880');
  });

  testWidgets('Receiver separates panes at a hinge and stacks on resize', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(760, 760);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final computer = DiscoveredHost(
      HostAddress('192.0.2.1', 'a' * 64),
      'Engineering workstation with a long name for the conference room display',
    );
    final controller = ReceiverController()..nearby = [computer];
    addTearDown(controller.dispose);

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

    final nearby = find.text('Nearby computers');
    final connect = find.text('Scan connection QR');
    expect(tester.getTopLeft(nearby).dx, lessThan(370));
    expect(tester.getTopLeft(connect).dx, greaterThan(390));
    final connectFocus = await _focusControl(
      tester,
      find.widgetWithText(CloudButton, 'Scan connection QR'),
    );

    tester.view.physicalSize = const Size(390, 760);
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(connect).dy,
      lessThan(tester.getTopLeft(nearby).dy),
    );
    expect(controller.nearby.single, same(computer));
    expect(FocusManager.instance.primaryFocus, same(connectFocus));
    final settings = find.byKey(const PageStorageKey('receiver-actions'));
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
          greaterThan(tester.getTopLeft(nearby).dx),
        );
      }
      expect(controller.nearby.single, same(computer));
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
