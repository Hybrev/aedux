import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../session/host_service.dart';
import '../session/local_link.dart';
import 'shared.dart';

class HostPage extends StatefulWidget {
  const HostPage(this.host, {super.key});

  final HostService host;

  @override
  State<HostPage> createState() => _HostPageState();
}

class _HostPageState extends State<HostPage> {
  String? _address;
  bool _savingApproval = false;

  Future<void> _decide(bool approved) async {
    setState(() => _savingApproval = true);
    try {
      await widget.host.approve(approved);
    } finally {
      if (mounted) setState(() => _savingApproval = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.host,
    builder: (context, _) {
      final host = widget.host;
      final address = host.addresses.contains(_address)
          ? _address
          : host.addresses.firstOrNull;
      final invite = host.invite(address);
      final pending = host.pairing;
      final device = host.connectedDevice;
      final mode = host.activeMode;
      final pairPanel = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Pair a phone', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 8),
          if (!host.listening) const StatusText('Starting local host…'),
          if (host.listening)
            FilledButton(
              onPressed: pending == null ? host.newCode : null,
              child: Text(
                invite == null ? 'Show pairing code' : 'Generate new code',
              ),
            ),
          if (host.addresses.length > 1) ...[
            const SizedBox(height: 8),
            DropdownButton<String>(
              value: address,
              isExpanded: true,
              onChanged: (value) => setState(() => _address = value),
              items: [
                for (final ip in host.addresses)
                  DropdownMenuItem(value: ip, child: Text(ip)),
              ],
            ),
          ],
          if (invite != null) ...[
            const SizedBox(height: 12),
            Text('Scan with Aevro on Android. This code expires in 3 minutes.'),
            Semantics(
              label: 'Pairing QR code. Manual code follows.',
              child: QrImageView(
                data: invite.qr,
                size: 184,
                backgroundColor: Colors.white,
              ),
            ),
            SelectableText('Computer address: ${invite.host.address}'),
            SelectableText(invite.manualCode),
            TextButton(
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
          ],
          if (pending != null && pending.token == null && !pending.denied) ...[
            StatusText('Allow ${pending.name} to connect?'),
            Wrap(
              spacing: 8,
              children: [
                FilledButton(
                  onPressed: _savingApproval ? null : () => _decide(true),
                  child: const Text('Approve'),
                ),
                TextButton(
                  onPressed: _savingApproval ? null : () => _decide(false),
                  child: const Text('Decline'),
                ),
              ],
            ),
          ],
        ],
      );
      final devicePanel = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Session', style: Theme.of(context).textTheme.titleLarge),
          StatusText(
            device != null && mode != null
                ? '$device · ${modeName(mode == DisplayMode.extend)} · Wi-Fi'
                : host.busy
                ? 'Starting desktop session…'
                : 'No phone connected.',
          ),
          if (device != null)
            TextButton(
              onPressed: host.endSession,
              child: const Text('Disconnect'),
            ),
          if (!host.canExtend)
            const Text(
              'Extend is unavailable. Mirror is available with screen access.',
            ),
          if (host.displays.isNotEmpty)
            DropdownButton<String>(
              value:
                  host.displays.any(
                    (display) => display.id == host.mirrorSource,
                  )
                  ? host.mirrorSource
                  : null,
              hint: const Text('Default display for Mirror'),
              isExpanded: true,
              onChanged: device == null ? host.selectMirrorSource : null,
              items: [
                for (final display in host.displays)
                  DropdownMenuItem(
                    value: display.id,
                    child: Text(display.name),
                  ),
              ],
            ),
          TextButton(
            onPressed: host.refreshDisplays,
            child: const Text('Refresh displays'),
          ),
          const SizedBox(height: 12),
          Text('Paired phones', style: Theme.of(context).textTheme.titleLarge),
          if (host.paired.isEmpty) const StatusText('No paired phones yet.'),
          for (final phone in host.paired.entries)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(phone.value),
              trailing: TextButton(
                onPressed: () async {
                  final confirmed = await showDialog<bool>(
                    context: context,
                    builder: (context) => AlertDialog(
                      title: const Text('Forget phone?'),
                      content: Text('${phone.value} will need to pair again.'),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(context, false),
                          child: const Text('Cancel'),
                        ),
                        FilledButton(
                          onPressed: () => Navigator.pop(context, true),
                          child: const Text('Forget phone'),
                        ),
                      ],
                    ),
                  );
                  if (confirmed == true) await host.forget(phone.key);
                },
                child: const Text('Forget'),
              ),
            ),
        ],
      );
      return SetupPage(
        title: host.name,
        width: 880,
        sections: [
          if (host.error case final error?) StatusText(error),
          LayoutBuilder(
            builder: (context, bounds) {
              if (bounds.maxWidth < 680) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    pairPanel,
                    const SizedBox(height: 24),
                    devicePanel,
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: pairPanel),
                  const SizedBox(width: 32),
                  Expanded(child: devicePanel),
                ],
              );
            },
          ),
        ],
      );
    },
  );
}
