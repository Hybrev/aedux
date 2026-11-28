import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'platform/desktop_capture.dart';
import 'session/host_service.dart';
import 'session/local_link.dart';
import 'session/receiver_controller.dart';
import 'ui/host_page.dart';
import 'ui/receiver_page.dart';
import 'ui/shared.dart';

void main() {
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Aedux',
    theme: aeduxTheme(),
    darkTheme: aeduxTheme(brightness: Brightness.dark),
    highContrastTheme: aeduxTheme(highContrast: true),
    highContrastDarkTheme: aeduxTheme(
      brightness: Brightness.dark,
      highContrast: true,
    ),
    home: const _Startup(),
  );
}

class _Startup extends StatefulWidget {
  const _Startup();

  @override
  State<_Startup> createState() => _StartupState();
}

class _StartupState extends State<_Startup> {
  HostService? _host;
  ReceiverController? _receiver;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    if (Platform.isAndroid || Platform.isMacOS || Platform.isWindows) {
      unawaited(_start());
    }
  }

  Future<void> _start() async {
    try {
      if (Platform.isAndroid) {
        final receiver = ReceiverController();
        setState(() => _receiver = receiver);
        await receiver.initialize();
      } else {
        final store = await LocalStore.open();
        if (!mounted) return;
        final identity = await HostIdentity.load(store);
        if (!mounted) return;
        final computer = Platform.localHostname.split('.').first.trim();
        final host = HostService(
          store,
          identity,
          DesktopCapture(),
          computer.isEmpty
              ? 'Aedux host'
              : String.fromCharCodes(computer.runes.take(80)),
        );
        setState(() => _host = host);
        await host.start();
      }
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  void dispose() {
    final host = _host;
    if (host != null) {
      unawaited(
        host.shutdown().whenComplete(host.dispose).catchError((Object _) {}),
      );
    }
    _receiver?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_receiver case final receiver?) return ReceiverPage(receiver);
    if (_host case final host?) return HostPage(host);
    if (!Platform.isAndroid && !Platform.isMacOS && !Platform.isWindows) {
      return const SetupPage(
        sections: [
          StatusText(
            'Use Windows or macOS as the host and Android as the receiver.',
          ),
        ],
      );
    }
    return SetupPage(
      sections: [
        if (_failed) ...[
          const StatusText('Aedux could not start.'),
          CloudButton(
            onPressed: () {
              setState(() => _failed = false);
              unawaited(_start());
            },
            child: const Text('Retry'),
          ),
        ] else
          const StatusText('Starting Aedux…'),
      ],
    );
  }
}
