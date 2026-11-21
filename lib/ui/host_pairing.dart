import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../session/host_service.dart';
import '../session/local_link.dart';
import 'shared.dart';

class HostPairingDialog extends StatefulWidget {
  const HostPairingDialog({
    super.key, required this.host, this.transport = LinkTransport.lan,
  });

  final HostService host;
  final LinkTransport transport;

  @override
  State<HostPairingDialog> createState() => _HostPairingDialogState();
}

class _HostPairingDialogState extends State<HostPairingDialog> {
  String? _address;
  bool _manual = false;
  bool _generating = false;
  bool _hadCode = false;
  String? _result;
  String? _generationError;

  @override
  void initState() {
    super.initState();
    _hadCode = widget.host.pairing != null || widget.host.invite(
      widget.transport == LinkTransport.usb
          ? widget.host.usb.address : widget.host.addresses.firstOrNull,
      transport: widget.transport,
    ) != null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_hadCode && widget.host.pairing == null) _generate();
    });
  }

  Future<void> _generate() async {
    if (_generating || widget.host.pairing != null) return;
    setState(() {
      _generating = true;
      _result = null;
      _generationError = null;
    });
    try {
      await widget.host.newCode(transport: widget.transport);
    } catch (_) {
      if (mounted) {
        setState(() => _generationError = 'Could not generate a pairing code.');
      }
    } finally {
      if (mounted) {
        setState(() {
          _generating = false;
          _hadCode = _hadCode || widget.host.code != null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.host,
    builder: (context, _) {
      final host = widget.host;
      final wired = widget.transport == LinkTransport.usb;
      final address = wired
          ? host.usb.address
          : (host.addresses.contains(_address) ? _address : host.addresses.firstOrNull);
      final invite = host.invite(address, transport: widget.transport);
      final request = host.pairing;
      final awaitingApproval =
          request != null && request.token == null && !request.denied;
      final title = awaitingApproval
          ? 'Pair with ${request.name}?'
          : _manual
          ? 'Use a pairing code'
          : (wired ? 'Pair over USB' : 'Pair a phone');
      final content = <Widget>[
        if (awaitingApproval)
          HostApproval(
            key: ObjectKey(request),
            request: request,
            showTitle: false,
            onDecision: (approved) async {
              await host.approve(approved);
              if (!mounted) return;
              setState(() {
                if (request.token != null) {
                  _result = '${request.name} is paired.';
                } else if (request.denied && host.error == null) {
                  _result = 'Pairing declined.';
                }
              });
            },
          )
        else if (invite != null) ...[
          if (!wired && host.addresses.length > 1)
            InputDecorator(
              decoration: const InputDecoration(labelText: 'Computer address'),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  value: address,
                  isExpanded: true,
                  onChanged: (value) => setState(() => _address = value),
                  items: [
                    for (final ip in host.addresses)
                      DropdownMenuItem(value: ip, child: Text(ip)),
                  ],
                ),
              ),
            ),
          _PairingCode(invite: invite, manual: _manual),
          if (wired && _manual)
            const Text('On the phone, select USB tethering when entering the code.'),
          CloudButton(
            variant: CloudButtonVariant.secondary,
            onPressed: () => setState(() => _manual = !_manual),
            child: Text(_manual ? 'Show QR code' : 'Show pairing code'),
          ),
        ] else if (_generating)
          const StatusText('Generating pairing code…', icon: Icons.sync)
        else if (_result case final result?)
          StatusText(result, icon: Icons.info_outline)
        else if (_hadCode && host.error == null && _generationError == null)
          const StatusText('Pairing code expired', icon: Icons.timer_off_outlined),
        if ((_generationError ?? host.error) case final error?)
          StatusText(error, icon: Icons.error_outline),
      ];
      final actions = <Widget>[
        CloudButton(
          variant: CloudButtonVariant.text,
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
        if (!awaitingApproval && invite == null && !_generating)
          CloudButton(
            variant: CloudButtonVariant.secondary,
            onPressed: _generate,
            child: const Text('Generate a new code'),
          ),
      ];
      return Dialog(
        constraints: const BoxConstraints(maxWidth: 520),
        child: SizedBox(
          width: 520,
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(
                  container: true,
                  header: true,
                  namesRoute: true,
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.headlineMedium,
                  ),
                ),
                const SizedBox(height: 16),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 12,
                  children: content,
                ),
                const SizedBox(height: 16),
                Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 8,
                  runSpacing: 4,
                  children: actions,
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

class _PairingCode extends StatelessWidget {
  const _PairingCode({required this.invite, required this.manual});

  final PairInvite invite;
  final bool manual;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: 12,
    children: [
      Text(
        manual
            ? 'Enter this address and full pairing code in Aedux on your phone.'
            : 'Scan this code in Aedux on your phone, then approve the request here.',
      ),
      if (manual) ...[
        SelectableText('Computer address: ${invite.host.address}'),
        DecoratedBox(
          decoration: BoxDecoration(
            color: CloudSurfaces.of(context).selected,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: SelectableText(
              invite.manualCode,
              style: Theme.of(context).textTheme.titleLarge,
            ),
          ),
        ),
        CloudButton(
          variant: CloudButtonVariant.text,
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: invite.manualCode));
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Pairing code copied.')),
              );
            }
          },
          child: const Text('Copy pairing code'),
        ),
      ] else
        Wrap(
          spacing: 16,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Semantics(
              image: true,
              label: 'Pairing QR code',
              child: SizedBox.square(
                dimension: 184,
                child: QrImageView(
                  data: invite.qr,
                  backgroundColor: Colors.white,
                  errorStateBuilder: (_, _) => const Center(
                    child: Text('Could not display the QR code. Use the pairing code.'),
                  ),
                ),
              ),
            ),
            SizedBox(
              width: 160,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const StatusText('Ready to scan'),
                  Text(
                    'Approve pairing here after the scan.',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          ],
        ),
      Text(
        'Pairing codes expire after 3 minutes.',
        style: Theme.of(context).textTheme.bodySmall,
      ),
    ],
  );
}

class HostApproval extends StatefulWidget {
  const HostApproval({
    super.key,
    required this.request,
    required this.onDecision,
    this.showTitle = true,
  });

  final PairRequest request;
  final Future<void> Function(bool) onDecision;
  final bool showTitle;

  @override
  State<HostApproval> createState() => _HostApprovalState();
}

class _HostApprovalState extends State<HostApproval> {
  bool _saving = false;

  Future<void> _decide(bool approved) async {
    setState(() => _saving = true);
    try {
      await widget.onDecision(approved);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: 8,
    children: [
      if (widget.showTitle)
        StatusText('Pair with ${widget.request.name}?', icon: Icons.phone_android),
      const Text('Allow this phone to connect as a display.'),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          CloudButton(
            variant: CloudButtonVariant.secondary,
            onPressed: _saving ? null : () => _decide(false),
            child: const Text('Decline'),
          ),
          CloudButton(
            onPressed: _saving ? null : () => _decide(true),
            child: Text(_saving ? 'Saving…' : 'Approve'),
          ),
        ],
      ),
    ],
  );
}

class PairedPhonesDialog extends StatelessWidget {
  const PairedPhonesDialog({super.key, required this.host});

  final HostService host;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: host,
    builder: (context, _) => AlertDialog(
      scrollable: true,
      constraints: const BoxConstraints(maxWidth: 520),
      title: const Text('Paired devices'),
      content: SizedBox(
        width: 440,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (host.paired.isEmpty)
              const StatusText('No paired phones yet.', icon: Icons.phone_android),
            for (final phone in host.paired.entries) ...[
              Row(
                children: [
                  Expanded(
                    child: DeviceRow(name: phone.value, icon: Icons.phone_android),
                  ),
                  CloudButton(
                    variant: CloudButtonVariant.text,
                    onPressed: () async {
                      if (await confirmForget(context, phone.value)) {
                        await host.forget(phone.key);
                      }
                    },
                    child: const Text('Forget'),
                  ),
                ],
              ),
              const Divider(),
            ],
            if (host.pairedDeviceError case final error?)
              StatusText(error, icon: Icons.error_outline),
          ],
        ),
      ),
      actions: [
        CloudButton(
          variant: CloudButtonVariant.text,
          onPressed: () => Navigator.pop(context),
          child: const Text('Done'),
        ),
      ],
    ),
  );
}
