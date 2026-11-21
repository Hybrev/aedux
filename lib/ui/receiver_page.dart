import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../session/local_link.dart';
import '../session/receiver_controller.dart';
import 'receiver_layout.dart';
import 'receiver_pairing.dart';
import 'shared.dart';
import 'viewer.dart';

class ReceiverPage extends StatefulWidget {
  const ReceiverPage(this.receiver, {super.key});

  final ReceiverController receiver;

  @override
  State<ReceiverPage> createState() => _ReceiverPageState();
}

class _ReceiverPageState extends State<ReceiverPage> {
  String? _pairComputer;
  bool _sessionEnded = false;

  ReceiverController get receiver => widget.receiver;

  Future<void> _pair({PairInvite? invite, DiscoveredHost? nearby}) async {
    final details = await Navigator.of(context).push<PairingDetails>(
      MaterialPageRoute(
        builder: (_) => ReceiverPairingForm(invite: invite, nearby: nearby),
      ),
    );
    if (!mounted || details == null || receiver.pairing) return;
    final pin = details.invite.host.pin;
    _pairComputer =
        nearby?.name ??
        receiver.known[pin]?.name ??
        receiver.nearby.where((host) => host.host.pin == pin).firstOrNull?.name;
    await receiver.pair(details.invite, details.phoneName);
  }

  Future<void> _scan() async {
    final result = await Navigator.of(context).push<ScanResult>(
      MaterialPageRoute(builder: (_) => const PairingScanner()),
    );
    if (mounted && result != null) await _pair(invite: result.invite);
  }

  Future<void> _updateUsbAddress() async {
    await showDialog<void>(
      context: context,
      builder: (_) => _UsbAddressDialog(receiver),
    );
  }

  void _disconnect() {
    if (receiver.state == ReceiverState.connected ||
        receiver.state == ReceiverState.reconnecting) {
      setState(() => _sessionEnded = true);
    }
    unawaited(receiver.disconnect());
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: receiver,
    child: Viewer(
      receiver,
      onDisconnect: _disconnect,
      onUpdateUsbAddress: _updateUsbAddress,
    ),
    builder: (context, viewer) {
      if (receiver.viewing) return viewer!;
      if (_sessionEnded) {
        return SetupPage(
          title: 'Session ended',
          sections: const [
            StatusPanel(
              title: 'Disconnected',
              icon: Icons.check,
              detail: 'Return to your devices to start another session.',
            ),
          ],
          actions: [
            CloudButton(
              variant: CloudButtonVariant.secondary,
              onPressed: () => setState(() => _sessionEnded = false),
              child: const Text('Back to devices'),
            ),
          ],
        );
      }
      if (receiver.pairing) {
        return PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) receiver.cancelPairing();
          },
          child: SetupPage(
            title: 'Approve on your computer',
            sections: [
              StatusPanel(
                title: 'Waiting for approval',
                icon: Icons.sync,
                detail: _pairComputer == null
                    ? 'Choose Approve in Aedux on your computer.'
                    : 'On $_pairComputer, choose Approve to finish pairing.',
              ),
            ],
            actions: [
              CloudButton(
                variant: CloudButtonVariant.secondary,
                onPressed: receiver.cancelPairing,
                child: const Text('Cancel'),
              ),
            ],
          ),
        );
      }

      final selected = receiver.selected;
      final nearby = receiver.nearby
          .where((host) => !receiver.known.containsKey(host.host.pin))
          .toList();
      final scan = CloudButton(
        variant: CloudButtonVariant.secondary,
        onPressed: _scan,
        icon: const Icon(Icons.qr_code_scanner),
        child: const Text('Scan pairing code'),
      );
      final manual = CloudButton(
        variant: CloudButtonVariant.text,
        onPressed: () => _pair(),
        child: const Text('Enter code manually'),
      );
      final type = Theme.of(context).textTheme;
      return ReceiverLayout(
        message: receiver.message == null
            ? null
            : StatusPanel(title: receiver.message!, icon: Icons.info_outline),
        pairedDevices: [
          if (receiver.known.isNotEmpty) ...[
            Text('Paired computers', style: type.titleLarge),
            const SizedBox(height: 8),
            for (final host in receiver.known.values)
              DeviceRow(
                key: ValueKey(host.host.pin),
                name: host.name,
                icon: Icons.desktop_windows_outlined,
                detail: host.host.address,
                selected: host.host.pin == selected?.host.pin,
                onTap: () => receiver.select(host),
              ),
          ],
        ],
        nearbyDevices: [
          Text('Nearby computers', style: type.titleLarge),
          const SizedBox(height: 8),
          if (receiver.searching)
            const StatusPanel(
              title: 'Searching for devices',
              icon: Icons.sync,
              detail: 'Looking for computers on this network.',
            )
          else if (nearby.isEmpty)
            StatusPanel(
              title: receiver.known.isEmpty
                  ? 'No devices found'
                  : 'No new computers found',
              icon: Icons.desktop_windows_outlined,
              detail: 'Check that both devices are on the same network or scan the code on the computer.',
            ),
          for (final host in nearby)
            DeviceRow(
              key: ValueKey(host.host.pin),
              name: host.name,
              icon: Icons.desktop_windows_outlined,
              detail: '${host.host.address} · Pair with code',
              onTap: () => _pair(nearby: host),
            ),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: CloudButton(
              variant: CloudButtonVariant.text,
              onPressed: receiver.searching ? null : receiver.discover,
              child: const Text('Search again'),
            ),
          ),
        ],
        settings: [
          if (selected != null)
            _ConnectionSettings(
              computer: selected,
              receiver: receiver,
              onForget: () async {
                if (await confirmForget(context, selected.name) && mounted) {
                  await receiver.forget(selected);
                }
              },
            ),
        ],
        pairingActions: [scan, manual],
      );
    },
  );
}

class _ConnectionSettings extends StatelessWidget {
  const _ConnectionSettings({
    required this.computer,
    required this.receiver,
    required this.onForget,
  });

  final PairedHost computer;
  final ReceiverController receiver;
  final VoidCallback onForget;

  @override
  Widget build(BuildContext context) => CloudPanel(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        Text(computer.name, style: Theme.of(context).textTheme.titleLarge),
        if (computer.alternate != null)
          InputDecorator(
            decoration: const InputDecoration(labelText: 'Connection'),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<LinkTransport>(
                isExpanded: true,
                value: computer.host.transport,
                onChanged: (transport) {
                  if (transport != null) receiver.selectTransport(transport);
                },
                items: [
                  for (final transport in LinkTransport.values)
                    DropdownMenuItem(
                      value: transport,
                      child: Text(transport.label),
                    ),
                ],
              ),
            ),
          ),
        DisplayModePicker(
          mode: receiver.mode,
          canExtend: receiver.canExtend,
          onChanged: receiver.selectMode,
        ),
        CloudButton(onPressed: receiver.connect, child: const Text('Connect')),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: CloudButton(
            variant: CloudButtonVariant.text,
            onPressed: onForget,
            child: const Text('Forget selected computer'),
          ),
        ),
      ],
    ),
  );
}

class _UsbAddressDialog extends StatefulWidget {
  const _UsbAddressDialog(this.receiver);

  final ReceiverController receiver;

  @override
  State<_UsbAddressDialog> createState() => _UsbAddressDialogState();
}

class _UsbAddressDialogState extends State<_UsbAddressDialog> {
  late final TextEditingController _address = TextEditingController(
    text: widget.receiver.selected?.host.address,
  );
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  Future<void> _apply() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.receiver.updateUsbAddress(_address.text);
      if (mounted) Navigator.pop(context);
    } on LinkException catch (error) {
      if (mounted) {
        setState(() {
          _error = error.message;
          _saving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Update USB address'),
    content: TextField(
      controller: _address,
      enabled: !_saving,
      autofocus: true,
      decoration: InputDecoration(
        labelText: 'Address shown on the computer',
        errorText: _error,
      ),
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      onSubmitted: (_) => _apply(),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: _saving ? null : _apply,
        child: const Text('Reconnect'),
      ),
    ],
  );
}
