import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:aedux/platform/desktop_capture.dart';
import 'package:aedux/platform/usb_tether.dart';
import 'package:aedux/session/display_size.dart';
import 'package:aedux/session/host_service.dart';
import 'package:aedux/session/local_link.dart';
import 'package:aedux/session/peer.dart';
import 'package:aedux/session/refresh_rate.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

class TestCapture extends DesktopCapture {
  TestCapture({this.supportsExtendQuality = false});

  @override
  final bool supportsExtendQuality;

  final desktop = TestDesktop();
  List<int> offeredRates = const [];
  int starts = 0;
  StreamResolution? startResolution;
  final extendSizes = <DisplaySize>[];
  LinkException? sizedStartFailure;

  @override
  Future<CapturedDesktop> start({
    StreamResolution resolution = StreamResolution.native,
    required DisplaySize extendSize,
    List<int> refreshRates = const [60],
  }) async {
    starts++;
    offeredRates = refreshRates;
    startResolution = resolution;
    extendSizes.add(extendSize);
    final failure = sizedStartFailure;
    if (failure != null) throw failure;
    return desktop;
  }

  @override
  Future<bool> canExtend() async => true;
}

class _WindowsCapture extends TestCapture {
  WindowsExtendStatus status = WindowsExtendStatus.setupRequired;
  WindowsExtendStatus nextStatus = WindowsExtendStatus.setupRequired;
  ExtendSetupResult setupResult = ExtendSetupResult.installed;
  Completer<void>? finishSetup;
  LinkException? setupFailure;
  int setupCalls = 0;

  @override
  bool get supportsWindowsExtendSetup => true;

  @override
  Future<WindowsExtendStatus> windowsExtendStatus() async => status;

  @override
  Future<ExtendSetupResult> setupWindowsExtend() async {
    setupCalls++;
    await finishSetup?.future;
    if (setupFailure case final failure?) throw failure;
    status = nextStatus;
    return setupResult;
  }
}

class TestDesktop implements CapturedDesktop {
  @override
  int frameRate = 60;
  @override
  final ValueNotifier<CaptureDimensions?> dimensions = ValueNotifier(null);
  int openedPeers = 0;
  int closedPeers = 0;
  int closedDisplays = 0;
  final resolutions = <StreamResolution>[];
  Future<void> Function()? applyResolution;
  Future<void> Function()? negotiate;
  Future<void> Function()? finishClose;
  RelayCredentials? lastRelay;

  @override
  Future<void> setResolution(StreamResolution resolution) async {
    resolutions.add(resolution);
    await applyResolution?.call();
  }

  @override
  Future<HostPeer> connect(String offer, {RelayCredentials? relay}) async {
    lastRelay = relay;
    openedPeers++;
    await negotiate?.call();
    final answer = relay == null ? 'answer-$openedPeers' : offer;
    return HostPeer(answer, () async {
      closedPeers++;
    });
  }

  @override
  Future<void> close() async {
    closedDisplays++;
    await finishClose?.call();
  }
}

class ResolutionTestStore extends LocalStore {
  ResolutionTestStore(super.directory);
  bool rejectSave = false;

  @override
  Future<void> write(String name, Json data) async {
    if (rejectSave && name == 'extend-video') {
      throw FileSystemException('Could not save host settings.');
    }
    await super.write(name, data);
  }
}

class TestUsbTether extends UsbTether {
  @override
  String? address = '192.168.42.20';
  int generation = 0;
  int released = 0;

  @override
  Future<UsbRelayLease> prepare() async {
    final ip = address;
    if (ip == null) throw const LinkException('Reconnect USB.', 503);
    return UsbRelayLease(
      const RelayCredentials(
        'turn:127.0.0.1:1234?transport=udp',
        'host',
        'secret',
      ),
      RelayCredentials('turn:$ip:42619?transport=udp', 'receiver', 'secret'),
      ip,
      ++generation,
    );
  }

  @override
  bool isCurrent(UsbRelayLease lease) =>
      lease.address == address && lease.generation == generation;

  @override
  Future<void> release(UsbRelayLease lease) async {
    if (isCurrent(lease)) {
      generation++;
      released++;
    }
  }
}

TypeMatcher<LinkException> _status(int code) =>
    isA<LinkException>().having((failure) => failure.status, 'status', code);

Json _request(
  String id,
  ConnectionInvite invite, {
  String name = 'Test phone',
}) => {
  'session': id,
  'name': name,
  'invite': invite.secret,
  'operation': 'extend',
};

Future<String> _approve(
  HostService host,
  LocalClient client,
  String id, {
  String name = 'Test phone',
}) async {
  final transport = client.host.transport;
  await host.showConnectionQr(transport);
  final invite = host.invite(
    transport == LinkTransport.usb ? host.usb.address : client.host.address,
    transport,
  )!;
  await client.post('/connection/request', _request(id, invite, name: name));
  await host.decideConnection(host.connectionPrompt!, true);
  final result = await client.post('/connection/status', {'session': id});
  return field(result, 'token');
}

void main() {
  test('Discovery advertises updated Windows Extend readiness', () async {
    var ready = false;
    final server = await LocalDiscovery.advertise(
      'PC',
      'a' * 64,
      extendReady: () => ready,
    );
    addTearDown(server.close);
    final address = InternetAddress.loopbackIPv4;
    final probe = await RawDatagramSocket.bind(address, 0);
    addTearDown(probe.close);
    final reads = StreamIterator(
      probe.where((event) => event == RawSocketEvent.read),
    );
    addTearDown(reads.cancel);

    Future<Json> probeHost() async {
      probe.send(ascii.encode('aedux-discover/2'), address, server.port);
      expect(
        await reads.moveNext().timeout(const Duration(seconds: 2)),
        isTrue,
      );
      return jsonDecode(utf8.decode(probe.receive()!.data)) as Json;
    }

    expect((await probeHost())['extendReady'], isFalse);
    ready = true;
    expect((await probeHost())['extendReady'], isTrue);
  });

  test('Windows checks the driver after setup and after a restart', () async {
    final directory = await Directory.systemTemp.createTemp('aedux-setup-');
    addTearDown(() => directory.delete(recursive: true));
    final store = LocalStore(directory);
    final identity = await HostIdentity.load(store);
    final capture = _WindowsCapture();
    final host = HostService(store, identity, capture, 'PC');
    addTearDown(() async {
      await host.shutdown();
      host.dispose();
    });
    await host.start(loopbackOnly: true);
    final phone = LocalClient(
      HostAddress('127.0.0.1', identity.pin),
      port: host.localPort,
    );
    addTearDown(phone.close);

    final request = {'session': randomToken(), 'name': 'Phone'};
    await expectLater(
      phone.post('/connection/qr', request),
      throwsA(
        _status(409)
            .having((e) => e.message, 'message', contains('Set up Extend')),
      ),
    );
    expect(capture.setupCalls, 0);

    capture.setupResult = ExtendSetupResult.cancelled;
    final completion = capture.finishSetup = Completer<void>();
    final firstSetup = host.setupExtend();
    final duplicateSetup = host.setupExtend();
    expect(host.settingUpExtend, isTrue);
    expect(capture.setupCalls, 1);
    completion.complete();
    await Future.wait([firstSetup, duplicateSetup]);
    capture.finishSetup = null;
    expect(host.settingUpExtend, isFalse);
    expect(host.extendSetupMessage, contains('canceled'));
    expect(host.canExtend, isFalse);

    capture.setupFailure = const LinkException('Installation failed.');
    await host.setupExtend();
    expect(host.extendSetupMessage, 'Installation failed.');
    expect(host.canExtend, isFalse);

    capture.setupFailure = null;
    capture.setupResult = ExtendSetupResult.installed;
    await host.setupExtend();
    expect(host.extendSetupMessage, isNotNull);
    expect(host.canExtend, isFalse);

    capture.setupResult = ExtendSetupResult.restartRequired;
    capture.nextStatus = WindowsExtendStatus.restartRequired;
    await host.setupExtend();
    expect(host.windowsExtendStatus, WindowsExtendStatus.restartRequired);
    expect(host.canExtend, isFalse);
    await expectLater(
      phone.post('/connection/qr', request),
      throwsA(
        _status(409).having((e) => e.message, 'message', contains('Restart')),
      ),
    );

    capture.status = WindowsExtendStatus.ready;
    await host.refreshExtendSupport();
    expect(host.canExtend, isTrue);
    await phone.post('/connection/qr', request);
    expect(host.connectionPrompt?.generateQr, isTrue);
    expect(capture.setupCalls, 4);
    expect(capture.starts, 0);
  });

  test(
    'Windows rejects an approved Extend start when the driver disappears',
    () async {
      final directory = await Directory.systemTemp.createTemp('aedux-stale-');
      addTearDown(() => directory.delete(recursive: true));
      final store = LocalStore(directory);
      final identity = await HostIdentity.load(store);
      final capture = _WindowsCapture()..status = WindowsExtendStatus.ready;
      final host = HostService(store, identity, capture, 'PC');
      addTearDown(() async {
        await host.shutdown();
        host.dispose();
      });
      await host.start(loopbackOnly: true);
      final phone = LocalClient(
        HostAddress('127.0.0.1', identity.pin),
        port: host.localPort,
      );
      addTearDown(phone.close);

      expect(host.canExtend, isTrue);
      expect(capture.setupCalls, 0);
      final id = randomToken();
      final token = await _approve(host, phone, id);
      capture.status = WindowsExtendStatus.setupRequired;
      await expectLater(
        phone.post('/session/start', {
          'session': id,
          'mode': 'extend',
          'offer': 'offer',
          'clientDisplay': {'width': 1080, 'height': 2400},
        }, token: token),
        throwsA(
          _status(409)
              .having((e) => e.message, 'message', contains('Set up Extend')),
        ),
      );
      expect(host.canExtend, isFalse);
      expect(capture.starts, 0);
      await phone.post('/session/end', {'session': id}, token: token);

      capture.setupResult = ExtendSetupResult.installed;
      capture.nextStatus = WindowsExtendStatus.ready;
      await host.setupExtend();
      expect(host.canExtend, isTrue);
      expect(host.extendSetupMessage, isNull);
      final next = randomToken();
      final nextToken = await _approve(host, phone, next);
      final result = await phone.post('/session/start', {
        'session': next,
        'mode': 'extend',
        'offer': 'offer',
        'clientDisplay': {'width': 1080, 'height': 2400},
      }, token: nextToken);
      expect(result['appliedDisplay'], {'width': 1080, 'height': 2400});
      expect(capture.starts, 1);
    },
  );

  test('Extend fits small, large, and extreme viewports to monitor limits', () {
    for (final (width, height, fitted) in [
      (1179, 2556, '1179 × 2556'),
      (5120, 2880, '3965 × 2230'),
      (240, 480, '320 × 640'),
      (480, 240, '640 × 320'),
      (100, 10000, '320 × 4096'),
      (10000, 100, '4096 × 320'),
      (4096, 2160, '4096 × 2160'),
    ]) {
      final size = DisplaySize.fromCapture(width, height)!.fitMonitor();
      expect(size.toString(), fitted);
      expect(
        size.width * size.height,
        lessThanOrEqualTo(DisplaySize.maxPixels),
      );
    }
  });

  test('host refresh tiers preserve actual same-size capabilities', () {
    expect(refreshTiers([119.88, 89.91, 60], enabled: true), [120, 90, 60]);
    expect(refreshTiers([120, 60], enabled: true), [120, 60]);
    expect(refreshTiers([89.91], enabled: true), [90, 60]);
    expect(refreshTiers([144, '120', 60], enabled: true), [60]);
    expect(refreshTiers(null, enabled: true), [60]);
    expect(refreshTiers([120], enabled: false), [60]);
  });

  for (final reconnecting in [false, true]) {
    test(
      reconnecting
          ? 'Host disconnect during reconnect closes the active display and late peer'
          : 'Disconnect cancels a first offer whose native answer arrives late',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'aedux-race-test-',
        );
        final store = LocalStore(directory);
        addTearDown(() => directory.delete(recursive: true));
        final identity = await HostIdentity.load(store);
        final capture = TestCapture();
        final host = HostService(store, identity, capture, 'Host');
        await host.start(loopbackOnly: true);
        addTearDown(host.shutdown);
        final client = LocalClient(
          HostAddress('127.0.0.1', identity.pin),
          port: host.localPort,
        );
        addTearDown(client.close);
        final id = randomToken();
        final token = await _approve(host, client, id);
        Future<Json> start({bool resume = false}) =>
            client.post('/session/start', {
              'session': id,
              'mode': 'extend',
              'offer': 'test-offer',
              if (!resume) 'clientDisplay': {'width': 1080, 'height': 2400},
              'resume': resume,
            }, token: token);

        if (reconnecting) await start();
        final negotiation = Completer<void>();
        final answer = Completer<void>();
        capture.desktop.negotiate = () {
          negotiation.complete();
          return answer.future;
        };
        final starting = start(resume: reconnecting);
        final rejected = expectLater(
          starting,
          throwsA(
            isA<LinkException>().having((error) => error.status, 'status', 410),
          ),
        );
        try {
          await negotiation.future;
          await expectLater(
            client.post('/session/end', {
              'session': id,
            }, token: 'other-phone-token'),
            throwsA(_status(401)),
          );
          if (reconnecting) {
            await host.endSession();
          } else {
            await client.post('/session/end', {'session': id}, token: token);
          }
        } finally {
          answer.complete();
        }
        await rejected;
        expect(host.connectedDevice, isNull);
        expect(host.busy, isFalse);
        expect(capture.starts, 1);
        expect(capture.desktop.closedDisplays, 1);
        expect(capture.desktop.closedPeers, reconnecting ? 2 : 1);
      },
    );
  }

  test(
    'USB session resumes through a new tether address and rejects LAN fallback',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'aedux-usb-test-',
      );
      final store = LocalStore(directory);
      addTearDown(() => directory.delete(recursive: true));
      final identity = await HostIdentity.load(store);
      final usb = TestUsbTether();
      final capture = TestCapture();
      final host = HostService(
        store,
        identity,
        capture,
        'Test computer',
        usb: usb,
      );
      addTearDown(() async {
        await host.shutdown();
        host.dispose();
      });
      await host.start(loopbackOnly: true);
      final lan = LocalClient(
        HostAddress('127.0.0.1', identity.pin),
        port: host.localPort,
      );
      final wired = LocalClient(
        HostAddress('127.0.0.1', identity.pin, transport: LinkTransport.usb),
        port: host.usbBackendPort,
      );
      addTearDown(lan.close);
      addTearDown(wired.close);

      await host.showConnectionQr(LinkTransport.usb);
      final invitation = host.invite(usb.address, LinkTransport.usb)!;
      expect(
        ConnectionInvite.fromQr(invitation.qr).host.transport,
        LinkTransport.usb,
      );
      final id = randomToken();
      final request = _request(id, invitation);
      await expectLater(
        lan.post('/connection/request', request),
        throwsA(_status(403)),
      );
      await wired.post('/connection/request', request);
      expect(host.connectionPrompt?.transport, LinkTransport.usb);
      await expectLater(
        wired.post('/session/prepare', {'session': id}, token: randomToken()),
        throwsA(_status(401)),
      );
      expect(usb.generation, 0);
      expect(capture.starts, 0);
      await host.decideConnection(host.connectionPrompt!, true);
      final token = field(
        await wired.post('/connection/status', {'session': id}),
        'token',
      );

      const origin = 'v=0\r\n';
      String offer() =>
          '${origin}a=candidate:1 1 udp 9 ${usb.address} 50000 typ relay\r\n';
      Future<void> start({bool resume = false}) async {
        final preparation = await wired.post('/session/prepare', {
          'session': id,
          'resume': resume,
        }, token: token);
        expect(preparation['relay'], isA<Map>());
        final result = await wired.post('/session/start', {
          'session': id,
          'resume': resume,
          'mode': 'extend',
          'ticket': preparation['ticket'],
          'offer': offer(),
          if (!resume) 'clientDisplay': {'width': 1080, 'height': 2400},
        }, token: token);
        expect(result['answer'], offer());
      }

      await expectLater(
        wired.post('/session/start', {
          'session': id,
          'mode': 'extend',
          'offer': offer(),
        }, token: token),
        throwsA(_status(409)),
      );
      await start();
      expect(host.activeTransport, LinkTransport.usb);
      expect(capture.desktop.lastRelay?.username, 'host');
      usb.address = null;
      await expectLater(
        lan.post('/session/start', {
          'session': id,
          'resume': true,
          'mode': 'extend',
          'offer': 'sdp',
        }, token: token),
        throwsA(_status(401)),
      );
      await expectLater(
        wired.post('/session/prepare', {
          'session': id,
          'resume': true,
        }, token: token),
        throwsA(_status(503)),
      );
      expect(host.connectedDevice, 'Test phone');
      usb.address = '192.168.43.30';
      await start(resume: true);
      expect(capture.starts, 1);
      expect(capture.desktop.closedDisplays, 0);
      await wired.post('/session/end', {'session': id}, token: token);
      expect(capture.desktop.closedDisplays, 1);
      expect(usb.released, 1);

      final canceledId = randomToken();
      final canceledToken = await _approve(host, wired, canceledId);
      await wired.post('/session/prepare', {
        'session': canceledId,
      }, token: canceledToken);
      await wired.post('/connection/cancel', {'session': canceledId});
      expect(usb.released, 2);
      expect(host.connectionPending, isFalse);
      await expectLater(
        wired.post('/session/prepare', {
          'session': canceledId,
        }, token: canceledToken),
        throwsA(_status(401)),
      );
    },
  );

  test(
    'Host retries saving Extend quality and ignores retired settings',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'aedux-quality-save-',
      );
      final store = ResolutionTestStore(directory);
      addTearDown(() => directory.delete(recursive: true));
      final identity = await HostIdentity.load(store);
      final capture = TestCapture(supportsExtendQuality: true);
      final host = HostService(store, identity, capture, 'Test computer');
      addTearDown(host.shutdown);
      await File('${directory.path}/host-settings.json')
          .writeAsString('{invalid');
      await host.start(loopbackOnly: true);
      expect(host.extendQuality, StreamResolution.p1080);
      store.rejectSave = true;
      await host.selectExtendQuality(StreamResolution.native);
      expect(host.extendQuality, StreamResolution.native);
      expect(host.extendQualityUnsaved, isTrue);
      expect(host.savedExtendQuality, StreamResolution.p1080);
      store.rejectSave = false;
      await host.selectExtendQuality(StreamResolution.native);
      expect(host.extendQualityUnsaved, isFalse);
      expect(await store.read('extend-video'), {'resolution': 0});
      expect(capture.desktop.resolutions, isEmpty);
    },
  );

  for (final transport in LinkTransport.values) {
    test('Extend sizes each receiver independently over ${transport.name}', () async {
      final directory = await Directory.systemTemp.createTemp(
        'aedux-extend-size-',
      );
      final store = LocalStore(directory);
      addTearDown(() => directory.delete(recursive: true));
      const staleSize = {
        'customSize': {'width': 1920, 'height': 1080},
      };
      await store.write('extend-display', staleSize);
      final identity = await HostIdentity.load(store);
      final capture = TestCapture();
      final usb = TestUsbTether();
      final host = HostService(
        store,
        identity,
        capture,
        'Test computer',
        usb: usb,
      );
      addTearDown(() async {
        await host.shutdown();
        host.dispose();
      });
      await host.start(loopbackOnly: true);
      final wired = transport == LinkTransport.usb;
      final client = LocalClient(
        HostAddress('127.0.0.1', identity.pin, transport: transport),
        port: wired ? host.usbBackendPort : host.localPort,
      );
      addTearDown(client.close);

      Future<Json> start(
        String token,
        String id,
        Object? dimensions, {
        bool resume = false,
      }) async {
        final preparation = wired
            ? await client.post('/session/prepare', {
                'session': id,
                'resume': resume,
              }, token: token)
            : null;
        return client.post('/session/start', {
          'session': id,
          'mode': 'extend',
          'resume': resume,
          'offer': wired
              ? 'v=0\r\na=candidate:1 1 udp 9 ${usb.address} 50000 typ relay\r\n'
              : 'sdp',
          if (wired) 'ticket': preparation!['ticket'],
          'clientDisplay': ?dimensions,
        }, token: token);
      }

      const phone = {'width': 1179, 'height': 2556};
      const foldable = {'width': 2160, 'height': 1856};
      final firstId = randomToken();
      final phoneToken = await _approve(
        host,
        client,
        firstId,
        name: 'Regular phone',
      );
      final first = await start(phoneToken, firstId, phone);
      expect(first['appliedDisplay'], phone);
      expect(host.activeExtendDisplay?.video.toString(), '1178 × 2556');
      await expectLater(
        client.post('/connection/qr', {
          'session': randomToken(),
          'name': 'Foldable',
        }),
        throwsA(_status(409)),
      );
      final resumed = await start(phoneToken, firstId, foldable, resume: true);
      expect(resumed['appliedDisplay'], phone);
      expect(capture.starts, 1);
      expect(capture.desktop.closedDisplays, 0);
      final closing = Completer<void>();
      final release = Completer<void>();
      capture.desktop.finishClose = () {
        closing.complete();
        return release.future;
      };
      final ended = client.post('/session/end', {
        'session': firstId,
      }, token: phoneToken);
      try {
        await closing.future;
        await expectLater(
          client.post('/connection/qr', {
            'session': randomToken(),
            'name': 'Foldable',
          }),
          throwsA(_status(409)),
        );
      } finally {
        capture.desktop.finishClose = null;
        release.complete();
        await ended;
      }

      for (final dimensions in [foldable, phone]) {
        final id = randomToken();
        final token = await _approve(host, client, id);
        final response = await start(token, id, dimensions);
        expect(response['appliedDisplay'], dimensions);
        expect(host.activeExtendDisplay?.monitor.toJson(), dimensions);
        await client.post('/session/end', {'session': id}, token: token);
      }
      expect(capture.extendSizes.map((size) => size.toJson()), [
        phone,
        foldable,
        phone,
      ]);
      expect(capture.desktop.closedDisplays, 3);
      expect(await store.read('extend-display'), staleSize);

      for (final report in [
        null,
        {'width': 0, 'height': 1080},
      ]) {
        final id = randomToken();
        final token = await _approve(host, client, id);
        await expectLater(start(token, id, report), throwsA(_status(409)));
        if (wired) {
          await client.post('/session/end', {'session': id}, token: token);
        } else {
          await client.post('/connection/cancel', {'session': id});
        }
      }
      expect(capture.starts, 3);

      const oversized = {'width': 5120, 'height': 2880};
      const fitted = {'width': 3965, 'height': 2230};
      final oversizedId = randomToken();
      final foldableToken = await _approve(host, client, oversizedId);
      final oversizedReply = await start(foldableToken, oversizedId, oversized);
      expect(oversizedReply['appliedDisplay'], fitted);
      await client.post('/session/end', {
        'session': oversizedId,
      }, token: foldableToken);

      capture.sizedStartFailure = const LinkException(
        'Update the display driver.',
        409,
      );
      final failedId = randomToken();
      final failedToken = await _approve(host, client, failedId);
      await expectLater(
        start(failedToken, failedId, phone),
        throwsA(
          _status(409).having(
            (failure) => failure.message,
            'message',
            'Update the display driver.',
          ),
        ),
      );
      expect(capture.starts, 5);
      expect(host.activeExtendDisplay, isNull);
      expect(host.busy, isFalse);

      await client.post('/connection/cancel', {'session': failedId});
      capture.sizedStartFailure = null;
      final wrongMode = DisplaySize.parse(foldable)!;
      capture.desktop.dimensions.value = (monitor: wrongMode, video: wrongMode);
      final mismatchedId = randomToken();
      final mismatchedToken = await _approve(host, client, mismatchedId);
      await expectLater(
        start(mismatchedToken, mismatchedId, phone),
        throwsA(
          _status(409).having(
            (failure) => failure.message,
            'message',
            contains('1179 × 2556'),
          ),
        ),
      );
      expect(capture.desktop.closedDisplays, 5);
      expect(host.activeExtendDisplay, isNull);
      expect(host.busy, isFalse);
    });
  }

  test(
    'macOS changes Extend video quality without replacing the monitor',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'aedux-extend-quality-',
      );
      final store = LocalStore(directory);
      addTearDown(() => directory.delete(recursive: true));
      final identity = await HostIdentity.load(store);
      final capture = TestCapture(supportsExtendQuality: true);
      final host = HostService(store, identity, capture, 'Test computer');
      addTearDown(() async {
        await host.shutdown();
        host.dispose();
      });
      await host.start(loopbackOnly: true);
      final client = LocalClient(
        HostAddress('127.0.0.1', identity.pin),
        port: host.localPort!,
      );
      addTearDown(client.close);
      final id = randomToken();
      final token = await _approve(host, client, id);
      final session = {
        'session': id,
        'mode': 'extend',
        'offer': 'sdp',
        'clientDisplay': {
          'width': 3200,
          'height': 1440,
          'refreshRates': [119.88, 89.9],
        },
      };
      // Simulate the native display accepting the second offered tier.
      capture.desktop.frameRate = highRefreshEnabled ? 90 : 60;
      final initial = await client.post(
        '/session/start',
        session,
        token: token,
      );
      expect(capture.offeredRates, highRefreshEnabled ? [120, 90, 60] : [60]);
      expect(initial['frameRate'], capture.desktop.frameRate);
      expect(host.extendQuality, StreamResolution.p1080);
      expect(capture.startResolution, StreamResolution.p1080);
      final monitor = host.activeExtendDisplay!.monitor;
      expect(monitor.toString(), '3200 × 1440');
      expect(host.activeExtendDisplay!.video.toString(), '1920 × 864');

      await host.selectExtendQuality(StreamResolution.native);
      expect(host.activeExtendDisplay!.video, monitor);
      expect(capture.desktop.resolutions, [StreamResolution.native]);

      capture.desktop.applyResolution = () async =>
          throw StateError('capture rejected');
      await host.selectExtendQuality(StreamResolution.p720);
      expect(host.extendQualityError, isNotNull);
      expect(host.extendQuality, StreamResolution.native);
      expect(host.activeExtendDisplay!.video, monitor);
      expect(await store.read('extend-video'), {'resolution': 0});

      capture.desktop.applyResolution = null;
      await host.selectExtendQuality(StreamResolution.p720);
      expect(host.extendQualityError, isNull);
      expect(host.activeExtendDisplay!.video.toString(), '1280 × 576');
      final resumed = await client.post('/session/start', {
        ...session,
        'clientDisplay': null,
        'resume': true,
      }, token: token);
      expect(resumed['frameRate'], initial['frameRate']);
      expect(host.activeExtendDisplay!.monitor, monitor);
      expect(host.activeExtendDisplay!.video.toString(), '1280 × 576');
      expect(capture.starts, 1);
      expect(capture.desktop.closedDisplays, 0);

      final applied = (
        monitor: DisplaySize.fromCapture(1440, 3200)!,
        video: DisplaySize.fromCapture(576, 1280)!,
      );
      var notifications = 0;
      void onResize() => notifications++;
      host.addListener(onResize);
      capture.desktop.dimensions.value = applied;
      expect(notifications, 1);
      expect(host.activeExtendDisplay!.monitor, applied.monitor);
      expect(host.activeExtendDisplay!.video, applied.video);
      expect(await store.read('extend-video'), {'resolution': 720});
      await host.endSession();
      final afterEnd = notifications;
      capture.desktop.dimensions.value = null;
      expect(notifications, afterEnd);
      host.removeListener(onResize);

      final nextId = randomToken();
      final nextToken = await _approve(host, client, nextId);
      await client.post('/session/start', {
        ...session,
        'session': nextId,
        'clientDisplay': {'width': 1440, 'height': 3200},
      }, token: nextToken);
      expect(host.activeExtendDisplay!.monitor.toString(), '1440 × 3200');
      expect(host.activeExtendDisplay!.video.toString(), '576 × 1280');
      expect(capture.startResolution, StreamResolution.p720);
      await host.endSession();

      final restarted = HostService(
        store,
        identity,
        TestCapture(supportsExtendQuality: true),
        'Restarted',
      );
      addTearDown(() async {
        await restarted.shutdown();
        restarted.dispose();
      });
      await restarted.start(loopbackOnly: true);
      expect(restarted.extendQuality, StreamResolution.p720);
    },
  );

  test('Connection QR preserves the full pin and transport', () {
    final address = HostAddress(
      '192.0.2.1',
      'a' * 64,
      transport: LinkTransport.usb,
    );
    final original = ConnectionInvite(address, randomToken());
    final qr = ConnectionInvite.fromQr(original.qr);
    expect(qr.host.pin, address.pin);
    expect(qr.host.transport, LinkTransport.usb);
    expect(qr.secret, original.secret);
    expect(
      () => ConnectionInvite.fromQr(
        original.qr.replaceFirst('/connect', '/pair'),
      ),
      throwsA(isA<LinkException>()),
    );
    expect(
      () => ConnectionInvite.fromQr('aedux://192.0.2.1/connect?invite=%FF'),
      throwsA(isA<LinkException>()),
    );
  });

  test(
    'Nearby QR approval is separate from starting one Extend session',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'aedux-connect-test-',
      );
      final store = LocalStore(directory);
      addTearDown(() => directory.delete(recursive: true));
      final legacy = {tokenDigest('legacy-token'): 'Old phone'};
      await store.write('devices', legacy);
      final identity = await HostIdentity.load(store);
      final capture = TestCapture();
      final usb = TestUsbTether();
      final host = HostService(
        store,
        identity,
        capture,
        'Host',
        usb: usb,
        leaseDuration: const Duration(milliseconds: 500),
      );
      addTearDown(host.shutdown);
      await host.start(loopbackOnly: true);
      final endpoint = HostAddress('127.0.0.1', identity.pin);
      final client = LocalClient(endpoint, port: host.localPort);
      addTearDown(client.close);
      final unverified = LocalClient(
        HostAddress(endpoint.address, '0' * 64),
        port: host.localPort,
      );
      addTearDown(unverified.close);

      final id = randomToken();
      final nearby = {'session': id, 'name': 'Phone'};
      final details = {
        'session': id,
        'mode': 'extend',
        'offer': 'offer',
        'clientDisplay': {'width': 1080, 'height': 2400},
      };
      await expectLater(
        unverified.post('/connection/qr', nearby),
        throwsA(
          isA<LinkException>().having(
            (e) => e.message,
            'message',
            contains('verify'),
          ),
        ),
      );
      await expectLater(
        client.post('/pair/start', nearby),
        throwsA(_status(404)),
      );
      await expectLater(
        client.post('/session/start', details, token: 'legacy-token'),
        throwsA(_status(401)),
      );
      await client.post('/connection/qr', nearby);
      final qrPrompt = host.connectionPrompt!;
      expect(qrPrompt.generateQr, isTrue);
      expect(qrPrompt.name, 'Phone');
      expect(
        (await client.post('/connection/status', nearby))['state'],
        'waiting',
      );
      await expectLater(
        client.post('/connection/qr', {...nearby, 'session': randomToken()}),
        throwsA(_status(409)),
      );
      await host.decideConnection(qrPrompt, true);
      final invitation = host.invite(endpoint.address, LinkTransport.lan)!;
      expect(await client.post('/connection/status', nearby), {
        'state': 'qrReady',
      });
      await expectLater(
        client.post('/connection/request', _request(randomToken(), invitation)),
        throwsA(_status(409)),
      );

      await client.post(
        '/connection/request',
        _request(id, invitation, name: 'Changed name'),
      );
      expect(host.invite(endpoint.address, LinkTransport.lan), isNull);
      final extendPrompt = host.connectionPrompt!;
      expect(extendPrompt.generateQr, isFalse);
      expect(extendPrompt.name, 'Phone');
      await host.decideConnection(qrPrompt, true);
      expect(
        (await client.post('/connection/status', nearby))['state'],
        'waiting',
      );
      expect(capture.starts, 0);
      expect(usb.generation, 0);
      await host.decideConnection(extendPrompt, true);
      final token = field(
        await client.post('/connection/status', nearby),
        'token',
      );
      await expectLater(
        client.post('/session/start', {
          ...details,
          'mode': 'mirror',
        }, token: token),
        throwsA(_status(400)),
      );
      await expectLater(
        client.post('/session/start', {
          ...details,
          'session': randomToken(),
        }, token: token),
        throwsA(_status(401)),
      );
      final first = await client.post('/session/start', details, token: token);
      final resumed = await client.post('/session/start', {
        ...details,
        'resume': true,
      }, token: token);
      expect(first['answer'], 'answer-1');
      expect(resumed['answer'], 'answer-2');
      expect(capture.starts, 1);
      expect(capture.desktop.closedDisplays, 0);

      // Reap the short session lease on the next request.
      await Future<void>.delayed(const Duration(milliseconds: 600));
      await expectLater(
        client.post('/session/start', {
          ...details,
          'resume': true,
        }, token: token),
        throwsA(_status(401)),
      );
      await Future<void>.delayed(Duration.zero);
      expect(capture.desktop.closedDisplays, 1);
      await expectLater(
        client.post('/connection/qr', nearby),
        throwsA(_status(410)),
      );
      await expectLater(
        client.post('/connection/request', _request(id, invitation)),
        throwsA(_status(403)),
      );
      expect(await store.read('devices'), legacy);
    },
  );

  test('Decline, cancel and expiry release both approval stages and unused QR codes', () async {
    final directory = await Directory.systemTemp.createTemp(
      'aedux-expiry-test-',
    );
    final store = LocalStore(directory);
    addTearDown(() => directory.delete(recursive: true));
    final identity = await HostIdentity.load(store);
    final capture = TestCapture();
    var now = DateTime(2030);
    final host = HostService(store, identity, capture, 'Host', now: () => now);
    addTearDown(host.shutdown);
    await host.start(loopbackOnly: true);
    final endpoint = HostAddress('127.0.0.1', identity.pin);
    final client = LocalClient(endpoint, port: host.localPort);
    addTearDown(client.close);
    for (final stage in ['nearby', 'scan', 'extend', 'approved']) {
      for (final outcome in ['decline', 'cancel', 'expire']) {
        if (outcome == 'decline' && (stage == 'scan' || stage == 'approved')) {
          continue;
        }
        final id = randomToken();
        final pending = {'session': id, 'name': 'Phone'};
        String? token;
        await client.post('/connection/qr', pending);
        if (stage != 'nearby') {
          await host.decideConnection(host.connectionPrompt!, true);
        }
        if (stage == 'extend' || stage == 'approved') {
          final invite = host.invite(endpoint.address, LinkTransport.lan)!;
          await client.post('/connection/request', _request(id, invite));
        }
        if (stage == 'approved') {
          await host.decideConnection(host.connectionPrompt!, true);
          token = field(
            await client.post('/connection/status', pending),
            'token',
          );
        }
        switch (outcome) {
          case 'decline':
            await host.decideConnection(host.connectionPrompt!, false);
          case 'cancel':
            await client.post('/connection/cancel', pending);
          case 'expire':
            now = now.add(connectionWindow);
        }
        await expectLater(
          client.post('/connection/status', pending),
          throwsA(_status(outcome == 'decline' ? 403 : 410)),
        );
        expect(host.connectionPending, isFalse);
        expect(host.invite(endpoint.address, LinkTransport.lan), isNull);
        if (token != null) {
          await expectLater(
            client.post('/session/start', pending, token: token),
            throwsA(_status(401)),
          );
        }
      }
    }
    await host.showConnectionQr(LinkTransport.lan);
    final invite = host.invite(endpoint.address, LinkTransport.lan)!;
    now = now.add(connectionWindow);
    await expectLater(
      client.post('/connection/request', _request(randomToken(), invite)),
      throwsA(_status(403)),
    );
    expect(capture.starts, 0);
  });
}
