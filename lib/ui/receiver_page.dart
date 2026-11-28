import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../session/local_link.dart';
import '../session/receiver_controller.dart';
import 'adaptive_form.dart';
import 'app_motion.dart';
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

  Future<void> _scan() => _openPairing(useLink: false);

  Future<void> _useLink() => _openPairing(useLink: true);

  Future<void> _openPairing({required bool useLink}) async {
    if (_scanning) return;
    _scanning = true;
    final nearbyRequest = receiver.nearbyRequest;
    final expectedPin = receiver.expectedQrPin;
    final readSize = viewerDisplaySizeReader(context);
    final ConnectionInvite? invite;
    try {
      invite = await Navigator.of(context).push<ConnectionInvite>(
        _PairingRoute(
          reduceMotion: MediaQuery.disableAnimationsOf(context),
          builder: (_) => StatefulBuilder(
            builder: (context, setRouteState) => ListenableBuilder(
              listenable: receiver,
              builder: (context, _) {
                if (nearbyRequest != null &&
                    receiver.nearbyRequest != nearbyRequest) {
                  final computer = receiver.nearby
                      .where((item) => item.host.pin == expectedPin)
                      .firstOrNull;
                  return MotionEntrance(
                    trigger: 'expired',
                    animateOnMount: false,
                    child: SetupPage(
                      title: 'Connection invitation expired',
                      sections: const [
                        Text('Start pairing again to get a new invitation.'),
                      ],
                      actions: [
                        if (computer != null)
                          CloudButton(
                            onPressed: () {
                              Navigator.pop(context);
                              unawaited(receiver.requestNearby(computer));
                            },
                            child: const Text('Start pairing again'),
                          ),
                        CloudButton(
                          variant: CloudButtonVariant.secondary,
                          onPressed: () => Navigator.pop(context),
                          child: const Text('Back to connections'),
                        ),
                      ],
                    ),
                  );
                }
                return MotionEntrance(
                  trigger: useLink,
                  animateOnMount: false,
                  child: useLink
                      ? _PairingLinkForm(expectedPin: expectedPin)
                      : ConnectionScanner(
                          expectedPin: expectedPin,
                          onUseLink: () => setRouteState(() => useLink = true),
                        ),
                );
              },
            ),
          ),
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
      final step = receiver.connectionStep;
      return MotionEntrance(
        trigger: _sessionEnded ? 'ended' : step,
        child: _buildConnections(step),
      );
    },
  );

  Widget _buildConnections(ConnectionStep? step) {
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
    if (step != null) {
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
                  'Scan the QR or copy the connection link on ${receiver.pendingComputer}.',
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
            if (step == ConnectionStep.scanQr)
              CloudButton(
                onPressed: _useLink,
                variant: CloudButtonVariant.secondary,
                child: const Text('Use connection link'),
              ),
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
      message: switch (receiver.message) {
        final message? => MotionEntrance(
          trigger: message,
          child: StatusPanel(title: message, icon: Icons.info_outline),
        ),
        null => null,
      },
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
              detail: 'Use the same Wi-Fi network, or use the connection QR or link.',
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
      connectionActions: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          CloudButton(
            onPressed: _scan,
            icon: const Icon(Icons.qr_code_scanner),
            child: const Text('Scan connection QR'),
          ),
          CloudButton(
            onPressed: _useLink,
            variant: CloudButtonVariant.secondary,
            child: const Text('Use connection link'),
          ),
        ],
      ),
    );
  }
}

class _PairingRoute extends MaterialPageRoute<ConnectionInvite> {
  _PairingRoute({required super.builder, required bool reduceMotion})
    : _duration = reduceMotion ? Duration.zero : AppMotion.content,
      super(allowSnapshotting: false);

  final Duration _duration;

  @override
  Duration get transitionDuration => _duration;

  @override
  Duration get reverseTransitionDuration => _duration;
}

class _PairingLinkForm extends StatefulWidget {
  const _PairingLinkForm({this.expectedPin});

  final String? expectedPin;

  @override
  State<_PairingLinkForm> createState() => _PairingLinkFormState();
}

class _PairingLinkFormState extends State<_PairingLinkForm> {
  final _link = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _link.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted) return;
    final text = data?.text?.trim();
    if (text == null || text.isEmpty) {
      setState(() => _error = 'Copy the connection link first.');
      return;
    }
    _link.text = text;
    if (_error != null) setState(() => _error = null);
  }

  void _submit() {
    final raw = _link.text.trim();
    if (raw.isEmpty) {
      setState(() => _error = 'Enter the connection link from your computer.');
      return;
    }
    final ConnectionInvite invite;
    try {
      invite = ConnectionInvite.fromQr(raw);
    } on LinkException {
      setState(
        () =>
            _error = 'Copy a new connection link from Aedux on your computer.',
      );
      return;
    }
    if (widget.expectedPin case final expected?) {
      if (invite.host.pin != expected ||
          invite.host.transport != LinkTransport.lan) {
        setState(
          () => _error = 'Use the connection link from the selected computer.',
        );
        return;
      }
    }
    Navigator.pop(context, invite);
  }

  @override
  Widget build(BuildContext context) => AdaptiveForm(
    title: 'Use connection link',
    children: [
      const Text(
        'Choose Copy connection link in Aedux on your computer, then paste it here.',
      ),
      const SizedBox(height: 16),
      FormFieldInput(
        controller: _link,
        label: 'Connection link',
        keyboardType: TextInputType.url,
        error: _error,
        onChanged: (_) {
          if (_error != null) setState(() => _error = null);
        },
        onSubmit: _submit,
      ),
      const SizedBox(height: 16),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          CloudButton(
            onPressed: _paste,
            variant: CloudButtonVariant.secondary,
            child: const Text('Paste link'),
          ),
          CloudButton(
            onPressed: _submit,
            child: const Text('Request approval'),
          ),
        ],
      ),
    ],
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
