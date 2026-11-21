import 'dart:async';
import 'dart:io';

import 'package:aedux/platform/desktop_capture.dart';
import 'package:aedux/session/host_service.dart';
import 'package:aedux/session/local_link.dart';
import 'package:flutter_test/flutter_test.dart';

class TestCapture extends DesktopCapture {
  final desktop = TestDesktop();
  int starts = 0;
  StreamResolution? startResolution;

  @override
  Future<CapturedDesktop> start(
    DisplayMode mode,
    String? mirrorSource, {
    StreamResolution resolution = StreamResolution.p1080,
  }) async {
    starts++;
    startResolution = resolution;
    return desktop;
  }

  @override
  Future<bool> canExtend() async => true;
}

class TestDesktop implements CapturedDesktop {
  int openedPeers = 0;
  int closedPeers = 0;
  int closedDisplays = 0;
  final resolutions = <StreamResolution>[];
  Future<void> Function()? applyResolution;

  @override
  Future<void> setResolution(StreamResolution resolution) async {
    resolutions.add(resolution);
    await applyResolution?.call();
  }

  @override
  Future<HostPeer> connect(String offer) async {
    final answer = 'answer-${++openedPeers}';
    return HostPeer(answer, () async {
      closedPeers++;
    });
  }

  @override
  Future<void> close() async {
    closedDisplays++;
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

void main() {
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
      final extension = {'session': session, 'mode': 'extend', 'offer': 'sdp'};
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
