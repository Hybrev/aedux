import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../session/local_link.dart';
import 'shared.dart';

typedef PairingDetails = ({PairInvite invite, String phoneName});
typedef ScanResult = ({PairInvite? invite});

class ReceiverPairingForm extends StatefulWidget {
  const ReceiverPairingForm({super.key, this.invite, this.nearby});

  final PairInvite? invite;
  final DiscoveredHost? nearby;

  @override
  State<ReceiverPairingForm> createState() => _ReceiverPairingFormState();
}

class _ReceiverPairingFormState extends State<ReceiverPairingForm> {
  late final TextEditingController _address = TextEditingController(
    text: widget.nearby?.host.address,
  );
  final _code = TextEditingController();
  final _name = TextEditingController(text: 'Android phone');
  LinkTransport _transport = LinkTransport.lan;
  String? _nameError;
  String? _codeError;

  @override
  void dispose() {
    _address.dispose();
    _code.dispose();
    _name.dispose();
    super.dispose();
  }

  void _submit() {
    final phone = _name.text.trim();
    setState(() {
      _nameError = phone.isEmpty || phone.length > 80
          ? 'Enter a phone name up to 80 characters.'
          : null;
      _codeError = null;
    });
    if (_nameError != null) return;

    try {
      final invitation =
          widget.invite ?? PairInvite.fromManual(
            _address.text, _code.text, transport: _transport,
          );
      if (widget.nearby case final nearby?) {
        if (!nearby.host.pin.startsWith(invitation.host.pin)) {
          throw const LinkException('The code belongs to a different computer.');
        }
      }
      Navigator.pop<PairingDetails>(
        context,
        (invite: invitation, phoneName: phone),
      );
    } on LinkException catch (failure) {
      setState(() => _codeError = failure.message);
    }
  }

  @override
  Widget build(BuildContext context) => SetupPage(
    title: widget.invite == null ? 'Enter pairing code' : 'Pair this phone',
    sections: [
      Text(
        widget.invite == null
            ? 'Use the computer address and full pairing code shown in Aedux.'
            : 'This is the name your computer will show when it asks for approval.',
        style: const TextStyle(color: graphite),
      ),
      const SizedBox(height: 24),
      if (widget.invite == null) ...[
        if (widget.nearby == null)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Use USB tethering'),
            value: _transport == LinkTransport.usb,
            onChanged: (enabled) => setState(() {
              _transport = enabled == true ? LinkTransport.usb : LinkTransport.lan;
            }),
          ),
        _PairingField(
          controller: _address,
          label: 'Computer address',
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
        ),
        const SizedBox(height: 16),
        _PairingField(
          controller: _code,
          label: 'Pairing code',
          isCode: true,
          error: _codeError,
        ),
        const SizedBox(height: 16),
      ],
      _PairingField(
        controller: _name,
        label: 'Phone name',
        error: _nameError,
        onSubmit: _submit,
      ),
    ],
    actions: [
      CloudButton(onPressed: _submit, child: const Text('Request pairing')),
    ],
  );
}

class _PairingField extends StatelessWidget {
  const _PairingField({
    required this.controller,
    required this.label,
    this.keyboardType,
    this.isCode = false,
    this.error,
    this.onSubmit,
  });

  final TextEditingController controller;
  final String label;
  final TextInputType? keyboardType;
  final bool isCode;
  final String? error;
  final VoidCallback? onSubmit;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final errorText = error;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 4,
      children: [
        ExcludeSemantics(child: Text(label, style: theme.textTheme.labelLarge)),
        FocusRing(
          radius: 8,
          child: Semantics(
            label: label,
            child: TextField(
              controller: controller,
              keyboardType: keyboardType,
              autocorrect: !isCode,
              textCapitalization: isCode
                  ? TextCapitalization.characters
                  : TextCapitalization.none,
              textInputAction:
                  onSubmit == null ? TextInputAction.next : TextInputAction.done,
              onSubmitted: onSubmit == null ? null : (_) => onSubmit!(),
              style: isCode
                  ? theme.textTheme.bodyLarge?.copyWith(letterSpacing: 1)
                  : null,
              decoration: InputDecoration(
                enabledBorder:
                    errorText == null ? null : theme.inputDecorationTheme.errorBorder,
                focusedBorder:
                    errorText == null ? null : theme.inputDecorationTheme.focusedErrorBorder,
              ),
            ),
          ),
        ),
        if (errorText != null)
          StatusText(errorText, icon: Icons.warning_amber_outlined, color: graphite),
      ],
    );
  }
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
    if (_finished || !mounted || ModalRoute.of(context)?.isCurrent != true) return;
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
        'Point your camera at the QR code shown in Aedux on your computer.',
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
                      title: error.errorCode == MobileScannerErrorCode.permissionDenied
                          ? 'Camera access is off'
                          : 'Camera unavailable',
                      icon: Icons.no_photography_outlined,
                      detail: 'Enter the pairing code to pair without the camera.',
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
