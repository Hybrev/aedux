import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../session/local_link.dart';
import 'shared.dart';

class ConnectionScanner extends StatefulWidget {
  const ConnectionScanner({super.key, this.expectedPin});

  final String? expectedPin;

  @override
  State<ConnectionScanner> createState() => _ConnectionScannerState();
}

class _ConnectionScannerState extends State<ConnectionScanner> {
  String? _error;
  bool _finished = false;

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
      const Text(
        'Scan the connection QR on your computer.',
        style: TextStyle(color: graphite),
      ),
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
              errorBuilder: (context, error) => ColoredBox(
                color: cloudWhite,
                child: Center(
                  child: SingleChildScrollView(
                    child: StatusPanel(
                      title:
                          error.errorCode ==
                              MobileScannerErrorCode.permissionDenied
                          ? 'Camera access is off'
                          : 'Camera unavailable',
                      icon: Icons.no_photography_outlined,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ],
    actions: [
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
