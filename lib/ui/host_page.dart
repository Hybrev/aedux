import 'package:material_ui/material_ui.dart';

import '../platform/desktop_capture.dart';
import '../session/host_service.dart';
import '../session/local_link.dart';
import 'host_connection.dart';
import 'shared.dart';

class HostPage extends StatefulWidget {
  const HostPage(this.host, {super.key});

  final HostService host;

  @override
  State<HostPage> createState() => _HostPageState();
}

class _HostPageState extends State<HostPage> {
  final _connectionKey = GlobalKey();
  final _settingsKey = GlobalKey();

  HostService get host => widget.host;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: host,
    builder: (context, _) {
      final device = host.connectedDevice;
      final notices = <Widget>[
        if (host.error case final error?)
          StatusPanel(title: error, icon: Icons.error_outline),
        if (host.connectionMessage case final message?)
          StatusPanel(title: message, icon: Icons.info_outline),
      ];
      if (device != null) {
        return SetupPage(
          title: 'Session active',
          desktop: true,
          width: 600,
          sections: [
            for (final notice in notices) ...[
              notice,
              const SizedBox(height: 24),
            ],
            _ActiveSession(host: host, device: device),
          ],
        );
      }
      return Scaffold(
        appBar: setupAppBar(context, desktop: true),
        body: SafeArea(
          top: false,
          child: LayoutBuilder(
            builder: (context, bounds) {
              final wide = bounds.maxWidth >= 2 * 320 + 3 * 24;
              final connection = Column(
                key: _connectionKey,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 24,
                children: [
                  _HostConnection(host: host),
                  ...notices,
                ],
              );
              final settings = _HostSettings(key: _settingsKey, host: host);
              return KeepFocusVisible(
                constraints: bounds,
                child: Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: wide ? 1024 : 568),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 24),
                      child: wide
                          ? Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              spacing: 24,
                              children: [
                                Expanded(
                                  child: _HostPane(
                                    'host-connection',
                                    connection,
                                  ),
                                ),
                                Expanded(
                                  child: _HostPane('host-settings', settings),
                                ),
                              ],
                            )
                          : _HostPane(
                              'host-stacked',
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                spacing: 32,
                                children: [connection, settings],
                              ),
                            ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      );
    },
  );
}

class _HostPane extends StatelessWidget {
  const _HostPane(this.storageKey, this.child);

  final String storageKey;
  final Widget child;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    key: PageStorageKey(storageKey),
    padding: const EdgeInsets.only(top: 32, bottom: 24),
    primary: false,
    child: child,
  );
}

class _HostConnection extends StatelessWidget {
  const _HostConnection({required this.host});

  final HostService host;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: 24,
    children: [
      const ScreenTitle('Connect a display', desktop: true),
      if (!host.listening)
        const StatusText('Starting local host…', icon: Icons.sync)
      else if (!host.canExtend)
        _ExtendStatus(host)
      else if (host.connectionPrompt case final prompt?)
        CloudPanel(
          child: HostApproval(
            key: ValueKey((prompt.id, prompt.generateQr)),
            prompt: prompt,
            onDecision: (approved) => host.decideConnection(prompt, approved),
          ),
        )
      else if (host.inviteTransport case final transport?)
        CloudPanel(
          child: HostConnectionQr(
            key: ValueKey(transport),
            host: host,
            transport: transport,
          ),
        )
      else if (host.busy || host.connectionPending)
        const StatusText('Starting Extend…', icon: Icons.sync)
      else ...[
        Text('Choose ${host.name} on your phone.'),
        CloudButton(
          onPressed: () => host.showConnectionQr(LinkTransport.lan),
          icon: const Icon(Icons.qr_code_2),
          child: const Text('Show connection QR'),
        ),
      ],
    ],
  );
}

class _ExtendStatus extends StatelessWidget {
  const _ExtendStatus(this.host);

  final HostService host;

  @override
  Widget build(BuildContext context) {
    final status = host.windowsExtendStatus;
    final settingUp = host.settingUpExtend;
    final canSetUp = status == WindowsExtendStatus.setupRequired;
    return StatusPanel(
      title: settingUp
          ? 'Setting up Extend…'
          : canSetUp
          ? 'Set up your second display'
          : host.extendUnavailable,
      icon: settingUp ? Icons.sync : Icons.info_outline,
      detail: settingUp
          ? 'Approve the Windows prompt to install the display driver.'
          : canSetUp
          ? 'Windows needs the Aedux display driver to use your phone as a second monitor.'
          : null,
      action: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 8,
        children: [
          if (host.extendSetupMessage case final message?)
            StatusText(message, icon: Icons.info_outline),
          if (canSetUp)
            CloudButton(
              onPressed: settingUp || host.busy ? null : host.setupExtend,
              child: const Text('Set up Extend'),
            )
          else
            CloudButton(
              variant: CloudButtonVariant.secondary,
              onPressed: settingUp ? null : host.refreshExtendSupport,
              child: const Text('Check Extend support'),
            ),
        ],
      ),
    );
  }
}

class _HostSettings extends StatelessWidget {
  const _HostSettings({super.key, required this.host});

  final HostService host;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 24,
    children: [
      if (host.supportsExtendQuality)
        CloudPanel(child: _StreamQualitySelect(host)),
      CloudPanel(child: _UsbAdapterSettings(host)),
    ],
  );
}

class _ActiveSession extends StatelessWidget {
  const _ActiveSession({required this.host, required this.device});

  final HostService host;
  final String device;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 16,
    children: [
      const StatusText('Connected', icon: Icons.check),
      DeviceRow(name: device, icon: Icons.phone_android, detail: 'Receiver'),
      const Divider(),
      _SessionDetail(label: 'Connection', value: host.activeTransport.label),
      if (host.activeTransport == LinkTransport.usb)
        _SessionDetail(
          label: 'USB address',
          value: host.usb.address ?? 'Waiting for the USB tether',
        ),
      if (host.activeExtendDisplay case final display?) ...[
        _SessionDetail(
          label: 'Virtual monitor',
          value: '${display.monitor} px',
        ),
        _SessionDetail(label: 'Video target', value: '${display.video} px'),
        if (host.supportsExtendQuality) _StreamQualitySelect(host),
      ],
      const SizedBox(height: 8),
      CloudButton(onPressed: host.endSession, child: const Text('Disconnect')),
    ],
  );
}

class _UsbAdapterSettings extends StatelessWidget {
  const _UsbAdapterSettings(this.host);

  final HostService host;

  @override
  Widget build(BuildContext context) {
    final usb = host.usb;
    final selected = usb.adapters.any((adapter) => adapter.id == usb.selectedId)
        ? usb.selectedId
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        SectionHeading(
          'USB tethering',
          action: CloudIconButton(
            label: 'Refresh USB',
            icon: Icons.refresh,
            onPressed: host.busy ? null : host.refreshUsbAdapters,
          ),
        ),
        if (usb.adapters.isEmpty)
          const Text('Enable USB tethering on your phone.')
        else
          CloudSelect<String>(
            label: 'USB adapter',
            value: selected,
            placeholder: 'Select an adapter',
            onChanged: host.busy || host.connectionPending
                ? null
                : (id) => host.refreshUsbAdapters(selection: id),
            options: {
              '': 'Off',
              for (final adapter in usb.adapters)
                adapter.id: '${adapter.name} · ${adapter.address}',
            },
          ),
        if (usb.error case final message?)
          StatusText(message, icon: Icons.info_outline),
        if (usb.address != null)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: CloudButton(
              variant: CloudButtonVariant.secondary,
              onPressed: !host.canExtend || host.busy || host.connectionPending
                  ? null
                  : () => host.showConnectionQr(LinkTransport.usb),
              child: const Text('Show USB connection QR'),
            ),
          ),
      ],
    );
  }
}

class _StreamQualitySelect extends StatelessWidget {
  const _StreamQualitySelect(this.host);

  final HostService host;

  @override
  Widget build(BuildContext context) {
    final selected = host.extendQuality;
    final updating = host.updatingExtendQuality;
    final error = host.extendQualityError;
    final unsaved = host.extendQualityUnsaved;
    final select = host.selectExtendQuality;
    final enabled = host.listening && !host.busy && !updating;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        CloudSelect<StreamResolution>(
          label: 'Stream quality',
          value: selected,
          onChanged: enabled ? select : null,
          options: const {
            StreamResolution.p1080: 'Smooth (1080p)',
            StreamResolution.p720: 'Lower bandwidth (720p)',
            StreamResolution.native: 'Native',
          },
        ),
        if (updating || error != null)
          Semantics(
            liveRegion: true,
            child: Text(
              updating ? 'Updating stream resolution…' : error!,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: error == null
                    ? Theme.of(context).colorScheme.onSurfaceVariant
                    : Theme.of(context).colorScheme.error,
              ),
            ),
          ),
        if (unsaved)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: CloudButton(
              variant: CloudButtonVariant.text,
              onPressed: enabled ? () => select(selected) : null,
              child: const Text('Retry saving'),
            ),
          ),
      ],
    );
  }
}

class _SessionDetail extends StatelessWidget {
  const _SessionDetail({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisAlignment: MainAxisAlignment.spaceBetween,
    spacing: 12,
    children: [
      Flexible(
        child: Text(label, style: const TextStyle(color: graphite)),
      ),
      Flexible(
        child: Text(value, style: Theme.of(context).textTheme.titleMedium),
      ),
    ],
  );
}
