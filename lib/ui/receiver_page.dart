import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../session/local_link.dart';
import '../session/receiver_controller.dart';
import 'adaptive_form.dart';
import 'connection_scanner.dart';
import 'display_panes.dart';
import 'receiver_layout.dart';
import 'shared.dart';
import 'viewer.dart';

class ReceiverPage extends StatefulWidget {
  const ReceiverPage(this.receiver, {super.key});

  final ReceiverController receiver;

  @override
  State<ReceiverPage> createState() => _ReceiverPageState();
}

class _ReceiverPageState extends State<ReceiverPage> {
  bool _sessionEnded = false;
  bool _scanning = false;

  ReceiverController get receiver => widget.receiver;

  Future<void> _scan() async {
    if (_scanning) return;
    _scanning = true;
    final nearbyRequest = receiver.nearbyRequest;
    final expectedPin = receiver.expectedQrPin;
    final readSize = viewerDisplaySizeReader(context);
    final ConnectionInvite? invite;
    try {
      invite = await Navigator.of(context).push<ConnectionInvite>(
        MaterialPageRoute(
          builder: (_) => ConnectionScanner(expectedPin: expectedPin),
        ),
      );
    } finally {
      _scanning = false;
    }
    if (!mounted) return;
    if (invite != null) {
      await receiver.connectQr(
        invite,
        nearbyRequest: nearbyRequest,
        readDisplaySize: readSize,
      );
    } else if (nearbyRequest != null &&
        receiver.nearbyRequest == nearbyRequest) {
      receiver.cancelConnection();
    }
  }

  Future<void> _updateUsbAddress() =>
      showAdaptiveForm<void>(context, (_) => _UsbAddressDialog(receiver));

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
          actions: [
            CloudButton(
              onPressed: () => setState(() => _sessionEnded = false),
              child: const Text('Back to connections'),
            ),
          ],
          sections: const [StatusText('Disconnected', icon: Icons.check)],
        );
      }
      if (receiver.connectionStep case final step?) {
        return PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) receiver.cancelConnection();
          },
          child: SetupPage(
            title: switch (step) {
              ConnectionStep.waitingForQr => 'Waiting for a connection QR',
              ConnectionStep.scanQr => 'Scan the host QR',
              ConnectionStep.waitingForApproval => 'Approve on your computer',
            },
            sections: [
              StatusText(
                switch (step) {
                  ConnectionStep.waitingForQr =>
                    'Choose Generate QR on ${receiver.pendingComputer}.',
                  ConnectionStep.scanQr =>
                    'The QR is ready on ${receiver.pendingComputer}.',
                  ConnectionStep.waitingForApproval =>
                    'Approve Extend on the computer.',
                },
                icon: step == ConnectionStep.scanQr
                    ? Icons.qr_code
                    : Icons.timelapse,
              ),
            ],
            actions: [
              if (step == ConnectionStep.scanQr)
                CloudButton(onPressed: _scan, child: const Text('Scan QR')),
              CloudButton(
                onPressed: receiver.cancelConnection,
                variant: CloudButtonVariant.secondary,
                child: const Text('Cancel'),
              ),
            ],
          ),
        );
      }

      return ReceiverLayout(
        message: receiver.message == null
            ? null
            : StatusPanel(title: receiver.message!, icon: Icons.info_outline),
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
                title: 'Searching for computers',
                icon: Icons.sync,
              )
            else if (receiver.nearby.isEmpty)
              const StatusPanel(
                title: 'No nearby computers',
                icon: Icons.desktop_windows_outlined,
                detail: 'Use the same Wi-Fi network or scan the host QR.',
              ),
            for (final host in receiver.nearby)
              DeviceRow(
                key: ValueKey(host.host.pin),
                name: host.name,
                icon: Icons.desktop_windows_outlined,
                detail: host.extendReady == false
                    ? 'Extend needs setup on the PC.'
                    : host.host.address,
                onTap: () => receiver.requestNearby(host),
              ),
          ],
        ),
        connectionActions: CloudButton(
          onPressed: _scan,
          icon: const Icon(Icons.qr_code_scanner),
          child: const Text('Scan connection QR'),
        ),
      );
    },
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
    text: widget.receiver.activeHost?.address,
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
    if (!HostAddress.isSupportedAddress(_address.text.trim())) {
      setState(() => _error = 'Enter the IPv4 address shown on the computer.');
      return;
    }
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
