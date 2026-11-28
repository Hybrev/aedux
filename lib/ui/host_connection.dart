import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../session/host_service.dart';
import '../session/local_link.dart';
import 'shared.dart';

class HostConnectionQr extends StatefulWidget {
  const HostConnectionQr({
    super.key,
    required this.host,
    required this.transport,
  });

  final HostService host;
  final LinkTransport transport;

  @override
  State<HostConnectionQr> createState() => _HostConnectionQrState();
}

class _HostConnectionQrState extends State<HostConnectionQr> {
  String? _address;
  String? _copiedLink;

  Future<void> _copyLink(String link) async {
    await Clipboard.setData(ClipboardData(text: link));
    if (mounted) setState(() => _copiedLink = link);
  }

  @override
  Widget build(BuildContext context) {
    final host = widget.host;
    final transport = widget.transport;
    final wired = transport == LinkTransport.usb;
    final address = wired
        ? host.usb.address
        : host.addresses.contains(_address)
        ? _address
        : host.addresses.firstOrNull;
    final invite = host.invite(address, transport);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 16,
      children: [
        Semantics(
          liveRegion: true,
          child: SectionHeading('Connect over ${transport.label}'),
        ),
        if (!wired && host.addresses.length > 1)
          CloudSelect<String>(
            label: 'Computer address',
            value: address,
            onChanged: (value) => setState(() => _address = value),
            options: {for (final ip in host.addresses) ip: ip},
          ),
        if (invite != null) ...[
          const Text(
            'Scan this QR or paste the connection link in Aedux on your phone.',
          ),
          Align(
            child: Semantics(
              container: true,
              excludeSemantics: true,
              image: true,
              label: 'Connection QR',
              child: SizedBox.square(
                dimension: 184,
                child: QrImageView(
                  data: invite.qr,
                  backgroundColor: Colors.white,
                  errorStateBuilder: (_, _) =>
                      const Center(child: Text('Could not display the QR.')),
                ),
              ),
            ),
          ),
          CloudButton(
            variant: CloudButtonVariant.secondary,
            onPressed: () => _copyLink(invite.qr),
            child: const Text('Copy connection link'),
          ),
          if (_copiedLink == invite.qr)
            const StatusText('Connection link copied', icon: Icons.check),
          const Text('Expires after 3 minutes.'),
        ] else
          const StatusText(
            'No connection address available.',
            icon: Icons.info_outline,
          ),
        CloudButton(
          variant: CloudButtonVariant.secondary,
          onPressed: () => host.closeConnectionQr(transport),
          child: const Text('Close QR'),
        ),
      ],
    );
  }
}

class HostApproval extends StatefulWidget {
  const HostApproval({
    super.key,
    required this.prompt,
    required this.onDecision,
  });

  final ConnectionPrompt prompt;
  final Future<void> Function(bool) onDecision;

  @override
  State<HostApproval> createState() => _HostApprovalState();
}

class _HostApprovalState extends State<HostApproval> {
  bool _generating = false;

  Future<void> _decide(bool approved) async {
    if (!approved || !widget.prompt.generateQr) {
      await widget.onDecision(approved);
      return;
    }
    setState(() => _generating = true);
    try {
      await widget.onDecision(true);
    } finally {
      if (mounted) setState(() => _generating = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: 16,
    children: [
      Semantics(
        liveRegion: true,
        child: SectionHeading(
          widget.prompt.generateQr
              ? 'Generate a connection QR for ${widget.prompt.name}?'
              : 'Start Extend with ${widget.prompt.name}?',
        ),
      ),
      if (!widget.prompt.generateQr)
        Text('Connection over ${widget.prompt.transport.label}'),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          CloudButton(
            variant: CloudButtonVariant.secondary,
            onPressed: _generating ? null : () => _decide(false),
            child: const Text('Decline'),
          ),
          CloudButton(
            onPressed: _generating ? null : () => _decide(true),
            child: Text(
              _generating
                  ? 'Generating QR…'
                  : widget.prompt.generateQr
                  ? 'Generate QR'
                  : 'Approve',
            ),
          ),
        ],
      ),
    ],
  );
}
