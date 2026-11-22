import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../session/local_link.dart';
import '../session/receiver_controller.dart';
import 'adaptive_form.dart';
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
  bool _manualOpen = false;

  ReceiverController get receiver => widget.receiver;

  Future<void> _pairManually({DiscoveredHost? nearby}) async {
    if (_manualOpen || receiver.pairing) return;
    _manualOpen = true;
    try {
      await showAdaptiveForm<void>(
        context,
        (_) => ReceiverPairingForm(
          nearby: nearby,
          onRequest: (invite) => receiver.pair(invite, showFailure: false),
          onCancel: receiver.cancelPairing,
        ),
      );
    } finally {
      _manualOpen = false;
    }
  }

  Future<void> _requestPairing(PairInvite invite) async {
    if (receiver.pairing) return;
    final pin = invite.host.pin;
    _pairComputer = receiver.known[pin]?.name ?? receiver.discovered(pin)?.name;
    await receiver.pair(invite);
  }

  Future<void> _scan() async {
    final result = await Navigator.of(context).push<ScanResult>(
      MaterialPageRoute(builder: (_) => const PairingScanner()),
    );
    if (!mounted || result == null) return;
    final invite = result.invite;
    if (invite == null) {
      await _pairManually();
    } else {
      await _requestPairing(invite);
    }
  }

  Future<void> _editNickname(PairedHost computer) => showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _NicknameDialog(
      computer: computer,
      onSave: (value) => receiver.setNickname(computer.host.pin, value),
    ),
  );

  Future<void> _updateUsbAddress() async {
    await showAdaptiveForm<void>(context, (_) => _UsbAddressDialog(receiver));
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
      if (receiver.pairing && !_manualOpen) {
        return PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) receiver.cancelPairing();
          },
          child: SetupPage(
            title: 'Approve on your computer',
            sections: [
              PairingApprovalStatus(
                computer: _pairComputer,
                onCancel: receiver.cancelPairing,
              ),
            ],
          ),
        );
      }

      final selected = receiver.selected;
      final nearby = receiver.unpairedNearby;
      final scan = CloudButton(
        variant: selected == null
            ? CloudButtonVariant.primary
            : CloudButtonVariant.secondary,
        onPressed: _scan,
        icon: const Icon(Icons.qr_code_scanner),
        child: const Text('Scan pairing code'),
      );
      final manual = CloudButton(
        variant: CloudButtonVariant.secondary,
        onPressed: _pairManually,
        child: const Text('Enter code manually'),
      );
      return ReceiverLayout(
        message: receiver.message == null
            ? null
            : StatusPanel(title: receiver.message!, icon: Icons.info_outline),
        pairedDevices: receiver.known.isEmpty
            ? null
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 8,
                children: [
                  const SectionHeading('Paired computers'),
                  for (final host in receiver.known.values)
                    DeviceRow(
                      key: ValueKey(host.host.pin),
                      name: host.displayName,
                      icon: Icons.desktop_windows_outlined,
                      detail: host.host.transport.label,
                      selected: host.host.pin == selected?.host.pin,
                      onTap: () => receiver.select(host),
                    ),
                ],
              ),
        nearbyDevices: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: [
            SectionHeading(
              'Nearby computers',
              action: CloudIconButton(
                label: 'Search again',
                icon: Icons.refresh,
                onPressed: receiver.searching ? null : receiver.discover,
              ),
            ),
            if (receiver.searching)
              const StatusPanel(
                title: 'Searching for devices',
                icon: Icons.sync,
              )
            else if (nearby.isEmpty)
              StatusPanel(
                title: receiver.known.isEmpty
                    ? 'No devices found'
                    : 'No new computers',
                icon: Icons.desktop_windows_outlined,
                detail: 'Use the same Wi-Fi network.',
              ),
            for (final host in nearby)
              DeviceRow(
                key: ValueKey(host.host.pin),
                name: host.name,
                icon: Icons.desktop_windows_outlined,
                detail: host.host.address,
                onTap: () => _pairManually(nearby: host),
              ),
          ],
        ),
        settings: selected == null
            ? null
            : _ConnectionSettings(
                computer: selected,
                receiver: receiver,
                onEditNickname: () => _editNickname(selected),
                onForget: () async {
                  if (await confirmForget(context, selected.displayName) &&
                      mounted) {
                    await receiver.forget(selected);
                  }
                },
              ),
        pairingActions: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: [scan, manual],
        ),
      );
    },
  );
}

class _ConnectionSettings extends StatelessWidget {
  const _ConnectionSettings({
    required this.computer,
    required this.receiver,
    required this.onEditNickname,
    required this.onForget,
  });

  final PairedHost computer;
  final ReceiverController receiver;
  final VoidCallback onEditNickname;
  final VoidCallback onForget;

  @override
  Widget build(BuildContext context) => CloudPanel(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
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
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: [
            CloudButton(
              variant: CloudButtonVariant.secondary,
              onPressed: onEditNickname,
              child: const Text('Edit nickname'),
            ),
            CloudButton(
              variant: CloudButtonVariant.secondary,
              onPressed: onForget,
              child: const Text('Forget computer'),
            ),
          ],
        ),
      ],
    ),
  );
}

class _NicknameDialog extends StatefulWidget {
  const _NicknameDialog({required this.computer, required this.onSave});

  final PairedHost computer;
  final Future<void> Function(String) onSave;

  @override
  State<_NicknameDialog> createState() => _NicknameDialogState();
}

class _NicknameDialogState extends State<_NicknameDialog> {
  late final _nickname = TextEditingController(text: widget.computer.nickname);
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _nickname.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.onSave(_nickname.text);
      if (mounted) Navigator.pop(context);
    } on LinkException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _saving = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: AlertDialog(
      scrollable: true,
      title: const Text('Edit nickname'),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 12,
        children: [
          Text('Leave blank to use ${widget.computer.name}.'),
          TextField(
            controller: _nickname,
            enabled: !_saving,
            autofocus: true,
            maxLength: PairedHost.maxNicknameLength,
            textInputAction: TextInputAction.done,
            decoration: InputDecoration(
              labelText: 'Nickname',
              errorText: _error,
            ),
            onSubmitted: (_) => _save(),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: Text(_saving ? 'Saving…' : 'Save'),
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
  Widget build(BuildContext context) => AdaptiveForm(
    title: 'Update USB address',
    children: [
      FormFieldInput(
        controller: _address,
        label: 'Address shown on the computer',
        enabled: !_saving,
        error: _error,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        onSubmit: _apply,
        onChanged: (_) {
          if (_error != null) setState(() => _error = null);
        },
      ),
      const SizedBox(height: 24),
      Wrap(
        alignment: WrapAlignment.end,
        spacing: 8,
        runSpacing: 8,
        children: [
          CloudButton(
            onPressed: () => Navigator.pop(context),
            variant: CloudButtonVariant.secondary,
            child: const Text('Cancel'),
          ),
          CloudButton(
            onPressed: _saving ? null : _apply,
            child: Text(_saving ? 'Reconnecting…' : 'Reconnect'),
          ),
        ],
      ),
    ],
  );
}
