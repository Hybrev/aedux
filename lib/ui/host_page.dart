import 'package:material_ui/material_ui.dart';

import '../platform/desktop_capture.dart';
import '../session/host_service.dart';
import '../session/local_link.dart';
import 'host_pairing.dart';
import 'shared.dart';

class HostPage extends StatelessWidget {
  const HostPage(this.host, {super.key});

  final HostService host;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: host,
    builder: (context, _) {
      final device = host.connectedDevice;
      final mode = host.activeMode;
      final request = host.pairing;
      final active = device != null && mode != null;
      return SetupPage(
        title: active ? 'Session active' : null,
        desktop: true,
        width: active ? 600 : 1024,
        sections: [
          if (host.error case final error?) ...[
            StatusPanel(title: error, icon: Icons.error_outline),
            const SizedBox(height: 16),
          ],
          if (request != null && request.token == null && !request.denied) ...[
            CloudPanel(
              child: HostApproval(
                key: ObjectKey(request),
                request: request,
                onDecision: host.approve,
              ),
            ),
            const SizedBox(height: 16),
          ],
          if (device != null && mode != null)
            _ActiveSession(host: host, device: device, mode: mode)
          else
            LayoutBuilder(
              builder: (context, bounds) {
                final devices = _HostDevices(host: host);
                final settings = _HostSettings(host: host);
                const gap = 24.0;
                if (bounds.maxWidth < 2 * 320 + gap) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: gap,
                    children: [devices, settings],
                  );
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: gap,
                  children: [
                    Expanded(child: devices),
                    Expanded(child: settings),
                  ],
                );
              },
            ),
        ],
      );
    },
  );
}

class _HostDevices extends StatelessWidget {
  const _HostDevices({required this.host});

  final HostService host;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: 12,
    children: [
      const ScreenTitle('Connect a display', desktop: true),
      Text(
        'Open Aedux on your phone, choose ${host.name}, then tap Connect.',
        style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
      ),
      const SizedBox(height: 8),
      StatusPanel(
        title: !host.listening
            ? 'Starting local host…'
            : host.busy
            ? 'Updating display session…'
            : 'Waiting for a phone',
        icon: host.listening && !host.busy ? Icons.phone_android : Icons.sync,
        detail: host.listening && !host.busy && host.paired.isEmpty
            ? 'Pair a phone before connecting.'
            : null,
      ),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          CloudButton(
            variant: CloudButtonVariant.secondary,
            onPressed: host.listening
                ? () => showDialog<void>(
                    context: context,
                    builder: (_) => HostPairingDialog(host: host),
                  )
                : null,
            icon: const Icon(Icons.qr_code),
            child: const Text('Pair with QR code'),
          ),
          CloudButton(
            variant: CloudButtonVariant.text,
            onPressed: () => showDialog<void>(
              context: context,
              builder: (_) => PairedPhonesDialog(host: host),
            ),
            child: const Text('Paired devices'),
          ),
        ],
      ),
    ],
  );
}

class _HostSettings extends StatelessWidget {
  const _HostSettings({required this.host});

  final HostService host;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return CloudPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          Text('Display settings', style: type.titleLarge),
          Text('Display mode', style: type.labelLarge),
          Text(
            host.canExtend ? 'Choose Extend or Mirror on your phone.' : 'Choose Mirror on your phone. Extend is unavailable on this computer.',
          ),
          if (host.displays.isNotEmpty)
            InputDecorator(
              decoration: const InputDecoration(labelText: 'Mirror display'),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  value:
                      host.displays.any(
                        (display) => display.id == host.mirrorSource,
                      )
                      ? host.mirrorSource
                      : null,
                  hint: const Text('Default display'),
                  isExpanded: true,
                  itemHeight: null,
                  onChanged: host.busy ? null : host.selectMirrorSource,
                  items: [
                    for (final display in host.displays)
                      DropdownMenuItem(
                        value: display.id,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Text(display.name),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          _StreamResolutionSelector(host),
          const Divider(),
          Text('Connection', style: type.labelLarge),
          const Text('Wi-Fi · Local network'),
          _UsbAdapterSettings(host),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: CloudButton(
              variant: CloudButtonVariant.text,
              onPressed: host.busy ? null : host.refreshDisplays,
              child: const Text('Refresh displays'),
            ),
          ),
        ],
      ),
    );
  }
}

class _ActiveSession extends StatelessWidget {
  const _ActiveSession({
    required this.host,
    required this.device,
    required this.mode,
  });

  final HostService host;
  final String device;
  final DisplayMode mode;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 16,
    children: [
      const StatusText('Connected', icon: Icons.check),
      DeviceRow(name: device, icon: Icons.phone_android, detail: 'Receiver'),
      const Divider(),
      _SessionDetail(
        label: 'Display mode',
        value: modeName(mode == DisplayMode.extend),
      ),
      _SessionDetail(label: 'Connection', value: host.activeTransport.label),
      if (host.activeTransport == LinkTransport.usb)
        _SessionDetail(
          label: 'USB address',
          value: host.usb.address ?? 'Waiting for the USB tether',
        ),
      _StreamResolutionSelector(host),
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
        ? usb.selectedId : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        Text('USB tethering', style: Theme.of(context).textTheme.labelLarge),
        if (usb.adapters.isEmpty)
          const Text('Connect your phone, enable USB tethering, then refresh. '
              'Your computer must recognize the phone as a USB network adapter.')
        else
          InputDecorator(
            decoration: const InputDecoration(labelText: 'USB adapter'),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                value: selected,
                hint: const Text('Select an adapter'),
                isExpanded: true,
                onChanged: host.busy || host.pairing != null ? null : (id) {
                  if (id != null) host.refreshUsbAdapters(selection: id);
                },
                items: [
                  const DropdownMenuItem(value: '', child: Text('Off')),
                  for (final adapter in usb.adapters)
                    DropdownMenuItem(
                      value: adapter.id,
                      child: Text('${adapter.name} · ${adapter.address}',
                          overflow: TextOverflow.ellipsis),
                    ),
                ],
              ),
            ),
          ),
        if (usb.error case final message?)
          StatusText(message, icon: Icons.info_outline),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (usb.address != null)
              CloudButton(
                variant: CloudButtonVariant.secondary,
                onPressed: host.busy ? null : () => showDialog<void>(
                  context: context,
                  builder: (_) => HostPairingDialog(
                    host: host, transport: LinkTransport.usb,
                  ),
                ),
                child: const Text('Pair over USB'),
              ),
            CloudButton(
              variant: CloudButtonVariant.text,
              onPressed: host.busy ? null : host.refreshUsbAdapters,
              child: const Text('Refresh USB'),
            ),
          ],
        ),
      ],
    );
  }
}

class _StreamResolutionSelector extends StatelessWidget {
  const _StreamResolutionSelector(this.host);

  final HostService host;

  @override
  Widget build(BuildContext context) {
    final enabled = host.listening && !host.busy && !host.updatingResolution;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        Semantics(
          label: 'Stream resolution',
          child: InputDecorator(
            decoration: InputDecoration(
              labelText: 'Stream resolution',
              enabled: enabled,
            ),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<StreamResolution>(
                value: host.resolution,
                isExpanded: true,
                itemHeight: null,
                onChanged: enabled
                    ? (resolution) {
                        if (resolution != null) {
                          host.selectResolution(resolution);
                        }
                      }
                    : null,
                items: [
                  for (final resolution in StreamResolution.values)
                    DropdownMenuItem(
                      value: resolution,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Text('${resolution.lines}p'),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        Semantics(
          liveRegion: true,
          child: Text(
            host.updatingResolution
                ? 'Updating stream resolution…'
                : host.resolutionError ?? 'Maximum video size. The stream may use a lower resolution.',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: host.resolutionError == null
                  ? Theme.of(context).colorScheme.onSurfaceVariant
                  : Theme.of(context).colorScheme.error,
            ),
          ),
        ),
        if (host.resolutionUnsaved)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: CloudButton(
              variant: CloudButtonVariant.text,
              onPressed: enabled
                  ? () => host.selectResolution(host.resolution)
                  : null,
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
