import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../session/local_link.dart';
import '../session/receiver_controller.dart';
import 'adaptive_form.dart';
import 'shared.dart';

String? computerAddressError(String address) =>
    HostAddress.isSupportedAddress(address.trim())
    ? null
    : 'Enter the IPv4 address shown on the computer.';

typedef ScanResult = ({PairInvite? invite});

class ReceiverPairingForm extends StatefulWidget {
  const ReceiverPairingForm({
    super.key,
    this.nearby,
    required this.onRequest,
    required this.onCancel,
  });

  final DiscoveredHost? nearby;
  final Future<PairingOutcome> Function(PairInvite) onRequest;
  final VoidCallback onCancel;

  @override
  State<ReceiverPairingForm> createState() => _ReceiverPairingFormState();
}

class _ReceiverPairingFormState extends State<ReceiverPairingForm> {
  late final TextEditingController _address = TextEditingController(
    text: widget.nearby?.host.address,
  );
  final _code = TextEditingController();
  LinkTransport _transport = LinkTransport.lan;
  String? _addressError;
  String? _codeError;
  String? _requestError;
  bool _pending = false;

  @override
  void dispose() {
    _address.dispose();
    _code.dispose();
    super.dispose();
  }

  void _dismiss() {
    if (_pending) widget.onCancel();
    Navigator.pop(context);
  }

  Future<void> _submit() async {
    if (_pending) return;
    final address = _address.text.trim();
    if (computerAddressError(address) case final error?) {
      setState(() => _addressError = error);
      return;
    }
    final PairInvite invitation;
    try {
      invitation = PairInvite.fromManual(
        address,
        _code.text,
        transport: _transport,
      );
      if (widget.nearby case final nearby?) {
        if (!nearby.host.pin.startsWith(invitation.host.pin)) {
          throw const LinkException(
            'The code belongs to a different computer.',
          );
        }
      }
    } on LinkException catch (failure) {
      setState(() => _codeError = failure.message);
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _pending = true;
      _addressError = null;
      _codeError = null;
      _requestError = null;
    });
    final outcome = await widget.onRequest(invitation);
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    if (outcome.approved) {
      Navigator.pop(context);
      return;
    }
    setState(() {
      _pending = false;
      final failure = outcome.failure;
      if (failure is PairingCodeException) {
        _codeError = failure.status == 403
            ? 'Code invalid or expired. Check it or get a new one on the computer.'
            : 'Code expired. Get a new one on the computer.';
      } else {
        _requestError = failure?.message;
      }
    });
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_pending,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop && _pending) _dismiss();
    },
    child: AdaptiveForm(
      title: _pending ? 'Approve on your computer' : 'Enter pairing code',
      onDismiss: _dismiss,
      children: [
        Visibility(
          visible: !_pending,
          maintainState: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 24,
            children: [
              if (widget.nearby == null)
                FocusRing(
                  child: CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: const Text('Use USB tethering'),
                    value: _transport == LinkTransport.usb,
                    onChanged: (enabled) => setState(() {
                      _transport = enabled == true
                          ? LinkTransport.usb
                          : LinkTransport.lan;
                    }),
                  ),
                ),
              FormFieldInput(
                controller: _address,
                label: 'Computer address',
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                error: _addressError,
                onChanged: (_) {
                  if (_addressError != null) {
                    setState(() => _addressError = null);
                  }
                },
              ),
              FormFieldInput(
                controller: _code,
                label: 'Full pairing code',
                capitalization: TextCapitalization.characters,
                error: _codeError,
                onChanged: (_) {
                  if (_codeError != null) setState(() => _codeError = null);
                },
                onSubmit: _submit,
              ),
              if (_requestError case final error?)
                StatusText(error, icon: Icons.warning_amber_outlined),
              CloudButton(
                onPressed: _submit,
                child: const Text('Request pairing'),
              ),
            ],
          ),
        ),
        if (_pending)
          PairingApprovalStatus(
            computer: widget.nearby?.name,
            onCancel: _dismiss,
          ),
      ],
    ),
  );
}

class PairingApprovalStatus extends StatelessWidget {
  const PairingApprovalStatus({
    super.key,
    this.computer,
    required this.onCancel,
  });

  final String? computer;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 24,
    children: [
      StatusText(
        computer == null
            ? 'Choose Approve in Aedux.'
            : 'On $computer, choose Approve.',
        icon: Icons.sync,
      ),
      CloudButton(
        variant: CloudButtonVariant.secondary,
        onPressed: onCancel,
        child: const Text('Cancel'),
      ),
    ],
  );
}

class PairingScanner extends StatefulWidget {
  const PairingScanner({super.key});

  @override
  State<PairingScanner> createState() => _PairingScannerState();
}

class _PairingScannerState extends State<PairingScanner> {
  String? _error;
  bool _finished = false;

  void _detect(BarcodeCapture capture) {
    if (_finished || !mounted || ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    final raw = capture.barcodes.firstOrNull?.rawValue;
    if (raw == null) return;
    try {
      final invite = PairInvite.fromQr(raw);
      _finished = true;
      Navigator.pop<ScanResult>(context, (invite: invite));
    } on LinkException catch (failure) {
      if (_error != failure.message) setState(() => _error = failure.message);
    }
  }

  @override
  Widget build(BuildContext context) => SetupPage(
    title: 'Scan pairing code',
    sections: [
      const Text(
        'Scan the code on your computer.',
        style: TextStyle(color: graphite),
      ),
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
      if (_error case final error?)
        StatusText(error, icon: Icons.warning_amber_outlined),
    ],
    actions: [
      CloudButton(
        variant: CloudButtonVariant.secondary,
        onPressed: () {
          _finished = true;
          Navigator.pop<ScanResult>(context, (invite: null));
        },
        child: const Text('Enter code instead'),
      ),
    ],
  );
}
