import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../session/local_link.dart';
import 'shared.dart';

class ConnectionScanner extends StatefulWidget {
  const ConnectionScanner({super.key, this.expectedPin, this.onUseLink});

  final String? expectedPin;
  final VoidCallback? onUseLink;

  @override
  State<ConnectionScanner> createState() => _ConnectionScannerState();
}

class _ConnectionScannerState extends State<ConnectionScanner> {
  String? _error;
  bool _finished = false;
  int _scannerAttempt = 0;

  Future<void> _openSettings() async {
    try {
      await const MethodChannel('aedux/device_info')
          .invokeMethod<void>('openAppSettings');
    } on PlatformException {
      _showSettingsFallback();
    } on MissingPluginException {
      _showSettingsFallback();
    }
  }

  void _showSettingsFallback() {
    if (!mounted) return;
    setState(() {
      _error = 'Open Aedux in Android Settings to allow camera access.';
    });
  }

  void _detect(BarcodeCapture capture) {
    if (_finished || !mounted || ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    final raw = capture.barcodes.firstOrNull?.rawValue;
    if (raw == null) return;
    try {
      final invite = ConnectionInvite.fromQr(raw);
      final expected = widget.expectedPin;
      if (expected != null &&
          (invite.host.pin != expected ||
              invite.host.transport != LinkTransport.lan)) {
        throw const LinkException('Scan the QR on the selected computer.');
      }
      _finished = true;
      Navigator.pop<ConnectionInvite>(context, invite);
    } on LinkException catch (failure) {
      if (_error != failure.message) setState(() => _error = failure.message);
    }
  }

  @override
  Widget build(BuildContext context) => SetupPage(
    title: 'Scan connection QR',
    sections: [
      const Text('Scan the connection QR on your computer.'),
      if (_error case final error?) ...[
        const SizedBox(height: 12),
        StatusText(error, icon: Icons.warning_amber_outlined),
      ],
      const SizedBox(height: 24),
      ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: ColoredBox(
          color: charcoal,
          child: AspectRatio(
            aspectRatio: 1.2,
            child: MobileScanner(
              key: ValueKey(_scannerAttempt),
              onDetect: _detect,
              overlayBuilder: (context, bounds) => IgnorePointer(
                child: Center(
                  child: SizedBox.square(
                    dimension: bounds.maxHeight * 0.64,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        border: Border.all(color: Colors.white, width: 2),
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                  ),
                ),
              ),
              errorBuilder: (context, error) {
                final denied =
                    error.errorCode == MobileScannerErrorCode.permissionDenied;
                return ColoredBox(
                  color: Theme.of(context).scaffoldBackgroundColor,
                  child: Center(
                    child: SingleChildScrollView(
                      child: StatusPanel(
                        title: denied
                            ? 'Camera access is off'
                            : 'Camera unavailable',
                        icon: Icons.no_photography_outlined,
                        action: Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            if (denied)
                              CloudButton(
                                onPressed: _openSettings,
                                child: const Text('Open Settings'),
                              ),
                            CloudButton(
                              variant: CloudButtonVariant.secondary,
                              onPressed: () => setState(() {
                                _error = null;
                                _scannerAttempt++;
                              }),
                              child: const Text('Retry camera'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    ],
    actions: [
      if (widget.onUseLink case final useLink?)
        CloudButton(
          onPressed: useLink,
          child: const Text('Use connection link'),
        ),
      CloudButton(
        variant: CloudButtonVariant.secondary,
        onPressed: () {
          _finished = true;
          Navigator.pop(context);
        },
        child: const Text('Cancel'),
      ),
    ],
  );
}
