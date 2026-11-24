import 'dart:async';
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
  final extendSizes = <DisplaySize?>[];
  LinkException? sizedStartFailure;

  @override
  Future<CapturedDesktop> start(
    DisplayMode mode,
    String? mirrorSource, {
    StreamResolution resolution = StreamResolution.p1080,
    DisplaySize? extendSize,
    List<int> refreshRates = const [60],
  }) async {
    starts++;
    offeredRates = refreshRates;
    startResolution = resolution;
    if (mode == DisplayMode.extend) extendSizes.add(extendSize);
    final failure = sizedStartFailure;
    if (mode == DisplayMode.extend && failure != null) throw failure;
    return desktop;
  }

  @override
  Future<bool> canExtend() async => true;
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
    if (rejectSave && name == 'host-settings') {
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

void main() {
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

  for (final revoke in [false, true]) {
    test(
      revoke
          ? 'Revocation during reconnect closes the active display and late peer'
          : 'Disconnect cancels a first offer whose native answer arrives late',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'aedux-race-test-',
        );
        final store = LocalStore(directory);
        addTearDown(() => directory.delete(recursive: true));
        final identity = await HostIdentity.load(store);
        const token = 'paired-test-token';
        final owner = tokenDigest(token);
        await store.write('devices', {
          owner: 'Phone',
          tokenDigest('other-phone-token'): 'Other phone',
        });
        final capture = TestCapture();
        final host = HostService(store, identity, capture, 'Host');
        await host.start(loopbackOnly: true);
        addTearDown(host.shutdown);
        final client = LocalClient(
          HostAddress('127.0.0.1', identity.pin),
          port: host.localPort,
        );
        addTearDown(client.close);
        Future<Json> start({bool resume = false}) =>
            client.post('/session/start', {
              'session': 'screen-session',
              'mode': 'extend',
              'offer': 'test-offer',
              if (!resume) 'clientDisplay': {'width': 1080, 'height': 2400},
              'resume': resume,
            }, token: token);

        if (revoke) await start();
        final negotiation = Completer<void>();
        final answer = Completer<void>();
        capture.desktop.negotiate = () {
          negotiation.complete();
          return answer.future;
        };
        final starting = start(resume: revoke);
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
              'session': 'screen-session',
            }, token: 'other-phone-token'),
            throwsA(
              isA<LinkException>().having(
                (error) => error.status,
                'status',
                410,
              ),
            ),
          );
          if (revoke) {
            await host.forget(owner);
            expect((await store.read('devices')).containsKey(owner), isFalse);
          } else {
            await client.post('/session/end', {
              'session': 'screen-session',
            }, token: token);
          }
        } finally {
          answer.complete();
        }
        await rejected;
        expect(host.connectedDevice, isNull);
        expect(host.busy, isFalse);
        expect(capture.starts, 1);
        expect(capture.desktop.closedDisplays, 1);
        expect(capture.desktop.closedPeers, revoke ? 2 : 1);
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

      await host.newCode(transport: LinkTransport.usb);
      final invitation = host.invite(
        usb.address,
        transport: LinkTransport.usb,
      )!;
      expect(
        PairInvite.fromQr(invitation.qr).host.transport,
        LinkTransport.usb,
      );
      expect(
        PairInvite.fromManual(
          invitation.host.address,
          invitation.manualCode,
          transport: LinkTransport.usb,
        ).host.transport,
        LinkTransport.usb,
      );
      final pairing = {'code': invitation.code, 'name': 'Test phone'};
      Matcher status(int code) =>
          isA<LinkException>().having((e) => e.status, 'status', code);
      await expectLater(lan.post('/pair/start', pairing), throwsA(status(403)));
      final request = await wired.post('/pair/start', pairing);
      await host.approve(true);
      final token =
          (await wired.post('/pair/status', request))['token'] as String;

      final id = randomToken();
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
        throwsA(status(409)),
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
        throwsA(status(409)),
      );
      await expectLater(
        wired.post('/session/prepare', {
          'session': id,
          'resume': true,
        }, token: token),
        throwsA(status(503)),
      );
      expect(host.activeMode, DisplayMode.extend);
      usb.address = '192.168.43.30';
      await start(resume: true);
      expect(capture.starts, 1);
      expect(capture.desktop.closedDisplays, 0);
      await wired.post('/session/end', {'session': id}, token: token);
      expect(capture.desktop.closedDisplays, 1);
      expect(usb.released, 1);
    },
  );

  test('Host applies and remembers resolution across sessions', () async {
    final directory = await Directory.systemTemp.createTemp(
      'aedux-resolution-',
    );
    final store = ResolutionTestStore(directory);
    addTearDown(() => directory.delete(recursive: true));
    final token = randomToken();
    await store.write('devices', {tokenDigest(token): 'Test phone'});
    final identity = await HostIdentity.load(store);
    final capture = TestCapture();
    final host = HostService(store, identity, capture, 'Test computer');
    addTearDown(() async {
      await host.shutdown();
      host.dispose();
    });

    await File('${directory.path}/host-settings.json')
        .writeAsString('{invalid');
    await host.start(loopbackOnly: true);
    expect(host.listening, isTrue);
    expect(host.resolution, StreamResolution.p1080);
    await host.selectResolution(StreamResolution.p720);
    expect(capture.desktop.resolutions, isEmpty);
    final client = LocalClient(
      HostAddress('127.0.0.1', identity.pin),
      port: host.localPort!,
    );
    addTearDown(client.close);
    final session = {
      'session': randomToken(),
      'mode': 'mirror',
      'offer': 'sdp',
    };
    await client.post('/session/start', session, token: token);
    expect(capture.startResolution, StreamResolution.p720);

    capture.desktop.applyResolution = () async =>
        throw StateError('apply failed');
    await host.selectResolution(StreamResolution.p1080);
    expect(host.resolution, StreamResolution.p720);
    expect(host.resolutionError, isNotNull);
    expect(await store.read('host-settings'), {'resolution': 720});

    capture.desktop.applyResolution = null;
    store.rejectSave = true;
    await host.selectResolution(StreamResolution.p540);
    expect(host.resolution, StreamResolution.p540);
    expect(host.resolutionUnsaved, isTrue);
    expect(await store.read('host-settings'), {'resolution': 720});
    store.rejectSave = false;
    await host.selectResolution(host.resolution);
    expect(host.resolutionUnsaved, isFalse);
    expect(host.resolutionError, isNull);
    expect(await store.read('host-settings'), {'resolution': 540});
    expect(capture.desktop.resolutions, [
      StreamResolution.p1080,
      StreamResolution.p540,
    ]);

    final applying = Completer<void>();
    capture.desktop.applyResolution = () => applying.future;
    final update = host.selectResolution(StreamResolution.p720);
    expect(host.updatingResolution, isTrue);
    await host.selectResolution(StreamResolution.p1080);
    expect(capture.desktop.resolutions.last, StreamResolution.p720);
    await client.post('/session/start', {
      ...session,
      'resume': true,
    }, token: token);
    expect(capture.starts, 1);
    expect(host.resolution, StreamResolution.p540);

    await host.endSession();
    applying.complete();
    await update;
    expect(host.activeMode, isNull);
    expect(host.updatingResolution, isFalse);
    expect(host.resolution, StreamResolution.p540);
    expect(await store.read('host-settings'), {'resolution': 540});

    final restarted = HostService(store, identity, TestCapture(), 'Restarted');
    addTearDown(() async {
      await restarted.shutdown();
      restarted.dispose();
    });
    await restarted.start(loopbackOnly: true);
    expect(restarted.resolution, StreamResolution.p540);
  });

  for (final transport in LinkTransport.values) {
    test('Extend sizes each receiver independently over ${transport.name}', () async {
      final directory = await Directory.systemTemp.createTemp(
        'aedux-extend-size-',
      );
      final store = LocalStore(directory);
      addTearDown(() => directory.delete(recursive: true));
      const phoneToken = 'regular-phone';
      const foldableToken = 'foldable-phone';
      const staleSize = {
        'customSize': {'width': 1920, 'height': 1080},
      };
      await store.write('devices', {
        tokenDigest(phoneToken): 'Regular phone',
        tokenDigest(foldableToken): 'Foldable',
      });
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

      TypeMatcher<LinkException> status(int code) => isA<LinkException>()
          .having((failure) => failure.status, 'status', code);

      const phone = {'width': 1179, 'height': 2556};
      const foldable = {'width': 2160, 'height': 1856};
      final firstId = randomToken();
      final first = await start(phoneToken, firstId, phone);
      expect(first['appliedDisplay'], phone);
      expect(host.activeExtendDisplay?.video.toString(), '1178 × 2556');
      await expectLater(
        start(foldableToken, randomToken(), foldable),
        throwsA(status(409)),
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
          start(foldableToken, randomToken(), foldable),
          throwsA(status(409)),
        );
      } finally {
        capture.desktop.finishClose = null;
        release.complete();
        await ended;
      }

      for (final (token, dimensions) in [
        (foldableToken, foldable),
        (phoneToken, phone),
      ]) {
        final id = randomToken();
        final response = await start(token, id, dimensions);
        expect(response['appliedDisplay'], dimensions);
        expect(host.activeExtendDisplay?.monitor.toJson(), dimensions);
        await client.post('/session/end', {'session': id}, token: token);
      }
      expect(capture.extendSizes.map((size) => size?.toJson()), [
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
        await expectLater(start(phoneToken, id, report), throwsA(status(409)));
        if (wired) {
          await client.post('/session/end', {'session': id}, token: phoneToken);
        }
      }
      expect(capture.starts, 3);

      const oversized = {'width': 5120, 'height': 2880};
      const fitted = {'width': 3965, 'height': 2230};
      final oversizedId = randomToken();
      final oversizedReply = await start(foldableToken, oversizedId, oversized);
      expect(oversizedReply['appliedDisplay'], fitted);
      await client.post('/session/end', {
        'session': oversizedId,
      }, token: foldableToken);

      capture.sizedStartFailure = const LinkException(
        'Update the display driver.',
        409,
      );
      await expectLater(
        start(phoneToken, randomToken(), phone),
        throwsA(
          status(409).having(
            (failure) => failure.message,
            'message',
            'Update the display driver.',
          ),
        ),
      );
      expect(capture.starts, 5);
      expect(host.activeExtendDisplay, isNull);
      expect(host.busy, isFalse);

      capture.sizedStartFailure = null;
      final wrongMode = DisplaySize.parse(foldable)!;
      capture.desktop.dimensions.value = (monitor: wrongMode, video: wrongMode);
      await expectLater(
        start(phoneToken, randomToken(), phone),
        throwsA(
          status(409).having(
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
      final token = randomToken();
      await store.write('devices', {tokenDigest(token): 'Test phone'});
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
      final session = {
        'session': randomToken(),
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

      await client.post('/session/start', {
        ...session,
        'session': randomToken(),
        'clientDisplay': {'width': 1440, 'height': 3200},
      }, token: token);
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
      expect(restarted.resolution, StreamResolution.p1080);
    },
  );

  test(
    'QR and manual codes round-trip with their corresponding certificate pins',
    () {
      final host = HostAddress('192.168.1.2', 'a' * 64);
      final original = PairInvite(host, '004095');
      final qr = PairInvite.fromQr(original.qr);
      final manual = PairInvite.fromManual(host.address, original.manualCode);
      expect(qr.host.pin, host.pin);
      expect(manual.host.pin, host.pin.substring(0, 16));
      expect(qr.code, manual.code);
      expect(manual.code, original.code);
      expect(
        () => PairInvite.fromQr('https://example.org/'),
        throwsA(isA<LinkException>()),
      );
    },
  );

  test(
    'Pinned TLS requires approval and a revoked phone loses access',
    () async {
      final directory = await Directory.systemTemp.createTemp('aedux-test-');
      final store = LocalStore(directory);
      final identity = await HostIdentity.load(store);
      final capture = TestCapture();
      final host = HostService(
        store,
        identity,
        capture,
        'Test computer',
        leaseDuration: const Duration(seconds: 2),
      );
      addTearDown(() async {
        await host.shutdown();
        host.dispose();
        await directory.delete(recursive: true);
      });

      await host.start(loopbackOnly: true);
      expect(host.listening, isTrue, reason: host.error);
      // Build the invite directly because the test connects over loopback.
      await host.newCode();
      expect(host.code, isNotNull);
      final invite = PairInvite(
        HostAddress('127.0.0.1', identity.pin),
        host.code!,
      );
      final attacker = LocalClient(
        HostAddress('127.0.0.1', '0' * 64),
        port: host.localPort!,
      );
      addTearDown(attacker.close);
      await expectLater(
        attacker.post('/pair/start', {
          'name': 'Test phone',
          'code': invite.code,
        }),
        throwsA(
          isA<LinkException>().having(
            (failure) => failure.message,
            'message',
            contains('verify'),
          ),
        ),
      );

      final manual = PairInvite.fromManual(
        invite.host.address,
        invite.manualCode,
      );
      final client = LocalClient(manual.host, port: host.localPort!);
      addTearDown(client.close);
      await expectLater(
        client.post('/capabilities', {}),
        throwsA(
          isA<LinkException>().having(
            (failure) => failure.status,
            'status',
            401,
          ),
        ),
      );
      final request = await client.post('/pair/start', {
        'name': 'Test phone',
        'code': manual.code,
      });
      final ticket = {'request': request['request']};
      expect(host.pairing?.name, 'Test phone');
      expect((await client.post('/pair/status', ticket))['approved'], isFalse);
      await expectLater(
        client.post('/pair/start', {
          'name': 'Other phone',
          'code': manual.code,
        }),
        throwsA(
          isA<LinkException>().having(
            (failure) => failure.status,
            'status',
            403,
          ),
        ),
      );

      await host.approve(true);
      final paired = await client.post('/pair/status', ticket);
      final token = paired['token'] as String;
      expect(paired['approved'], isTrue);
      expect(client.verifiedPin, identity.pin);
      expect(
        (await client.post('/capabilities', {}, token: token))['extend'],
        isTrue,
      );
      expect(await store.read('devices'), {tokenDigest(token): 'Test phone'});

      expect((await client.post('/pair/status', ticket))['token'], token);

      final session = randomToken();
      final extension = {
        'session': session,
        'mode': 'extend',
        'offer': 'sdp',
        'clientDisplay': {'width': 1080, 'height': 2400},
      };
      expect(
        (await client.post(
          '/session/start',
          extension,
          token: token,
        ))['answer'],
        'answer-1',
      );
      expect(host.activeMode, DisplayMode.extend);
      expect(
        (await client.post('/session/start', {
          ...extension,
          'resume': true,
        }, token: token))['answer'],
        'answer-2',
      );
      expect(capture.starts, 1);
      expect(capture.desktop.closedPeers, 1);
      expect(capture.desktop.closedDisplays, 0);

      await Future<void>.delayed(const Duration(seconds: 3));
      expect(host.activeMode, isNull);
      expect(capture.desktop.closedPeers, 2);
      expect(capture.desktop.closedDisplays, 1);
      await expectLater(
        client.post('/session/start', {
          ...extension,
          'resume': true,
        }, token: token),
        throwsA(
          isA<LinkException>().having(
            (failure) => failure.status,
            'status',
            410,
          ),
        ),
      );

      await host.forget(tokenDigest(token));
      await expectLater(
        client.post('/capabilities', {}, token: token),
        throwsA(
          isA<LinkException>().having(
            (failure) => failure.status,
            'status',
            401,
          ),
        ),
      );
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );
}
