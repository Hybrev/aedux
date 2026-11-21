import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../session/local_link.dart';
import '../session/peer.dart';

class UsbAdapter {
  const UsbAdapter(this.id, this.name, this.address, this.index);

  final String id;
  final String name;
  final String address;
  final int index;

  bool matches(UsbAdapter other) =>
      id == other.id && address == other.address && index == other.index;
}

class UsbRelayLease {
  const UsbRelayLease(this.host, this.receiver, this.address, this.generation);

  final RelayCredentials host;
  final RelayCredentials receiver;
  final String address;
  final int generation;
}

/// Serializes helper commands with adapter changes and never reuses an old
/// relay lease after a helper restart.
class UsbTether {
  static const _channel = MethodChannel('aedux/display');

  List<UsbAdapter> adapters = const [];
  String? selectedId;
  String? error;
  _UsbHelper? _helper;
  UsbAdapter? _bound;
  int _generation = 0;
  Future<void> _commands = Future.value();
  bool _closed = false;

  String? get address => _helper?.running == true ? _bound?.address : null;

  Future<T> _run<T>(Future<T> Function() action) {
    final operation = _commands.then((_) => action());
    _commands = operation.then<void>((_) {}, onError: (Object _) {});
    return operation;
  }

  Future<void> refresh(int backendPort, {String? selection}) => _run(() async {
    if (_closed) return;
    if (selection != null) selectedId = selection.isEmpty ? null : selection;
    try {
      final results = await _channel.invokeListMethod<Map>('usbAdapters') ?? [];
      adapters = [
        for (final entry in results)
          UsbAdapter(
            entry['id'] as String,
            entry['name'] as String,
            entry['address'] as String,
            entry['index'] as int,
          ),
      ];
      final selected = adapters
          .where((entry) => entry.id == selectedId)
          .firstOrNull;
      if (selected == null) {
        await _stop();
        error = selectedId != null
            ? 'Reconnect the cable and enable USB tethering on your phone.'
            : null;
      } else if (_helper?.running != true || !_bound!.matches(selected)) {
        await _stop();
        _helper = await _UsbHelper.start(selected, backendPort);
        _bound = selected;
        error = null;
      }
    } catch (_) {
      await _stop();
      error = 'Could not open USB tethering on this computer.';
    }
  });

  Future<UsbRelayLease> prepare() => _run(() async {
    final helper = _helper;
    final ip = address;
    if (_closed || helper == null || ip == null) {
      throw const LinkException('Reconnect the USB tether and try again.', 503);
    }
    try {
      final result = await helper.command({'action': 'prepare'});
      final host = RelayCredentials.fromJson(result['host'] as Json);
      final receiver = RelayCredentials.fromJson(result['receiver'] as Json);
      if (!RegExp(r'^turn:127\.0\.0\.1:[1-9][0-9]{0,4}\?transport=udp$')
              .hasMatch(host.url) ||
          receiver.url != 'turn:$ip:$usbLinkPort?transport=udp') {
        throw const FormatException('Invalid USB relay address');
      }
      return UsbRelayLease(host, receiver, ip, ++_generation);
    } catch (_) {
      await _stop();
      throw const LinkException('Could not start the USB video relay.', 503);
    }
  });

  bool isCurrent(UsbRelayLease lease) =>
      address == lease.address && _generation == lease.generation;

  Future<void> release(UsbRelayLease lease) => _run(() async {
    if (!isCurrent(lease)) return;
    try {
      await _helper!.command({'action': 'release'});
      _generation++;
    } catch (_) {
      await _stop();
    }
  });

  Future<void> _stop() async {
    final helper = _helper;
    _helper = null;
    _bound = null;
    _generation++;
    await helper?.close();
  }

  Future<void> close() => _run(() async {
    _closed = true;
    await _stop();
  });
}

class _UsbHelper {
  _UsbHelper(this._process)
    : _responses = StreamIterator(
        _process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
      ) {
    // Drain stderr so a failing helper cannot block the command channel.
    _process.stderr.drain<void>();
    _process.stdin.done.then<void>((_) {}, onError: (Object _) {});
    _process.exitCode.then((_) => running = false);
  }

  final Process _process;
  final StreamIterator<String> _responses;
  bool running = true;

  static Future<_UsbHelper> start(UsbAdapter adapter, int backendPort) async {
    final path = File(Platform.resolvedExecutable).parent.uri.resolve(
      Platform.isMacOS ? '../Helpers/aedux-usb-relay' : 'aedux-usb-relay.exe',
    );
    final helper = _UsbHelper(await Process.start(path.toFilePath(), []));
    try {
      await helper.command({
        'action': 'listen',
        'address': adapter.address,
        'index': adapter.index,
        'backendPort': backendPort,
      });
      return helper;
    } catch (_) {
      await helper.close();
      rethrow;
    }
  }

  Future<Json> command(Json command) async {
    _process.stdin.writeln(jsonEncode(command));
    await _process.stdin.flush().timeout(const Duration(seconds: 3));
    if (!await _responses.moveNext().timeout(const Duration(seconds: 3))) {
      throw const FormatException('USB helper exited');
    }
    final response = jsonDecode(_responses.current) as Json;
    if (response['ok'] != true) {
      throw const FormatException('USB helper rejected command');
    }
    return response;
  }

  Future<void> close() async {
    running = false;
    _process.kill();
    await _responses.cancel();
    await _process.stdin.close().catchError((Object _) {});
    await _process.exitCode;
  }
}
