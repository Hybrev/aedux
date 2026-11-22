import 'package:material_ui/material_ui.dart';

import '../platform/desktop_capture.dart';
import '../session/display_size.dart';
import '../session/host_service.dart';
import '../session/local_link.dart';
import 'adaptive_form.dart';
import 'host_pairing.dart';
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
  final _quality = ExpansibleController();

  HostService get host => widget.host;

  @override
  void dispose() {
    _quality.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: host,
    builder: (context, _) {
      final device = host.connectedDevice;
      final mode = host.activeMode;
      final request = host.pairing;
      final notices = <Widget>[
        if (host.error case final error?)
          StatusPanel(title: error, icon: Icons.error_outline),
        if (request != null && request.token == null && !request.denied)
          CloudPanel(
            child: HostApproval(
              key: ObjectKey(request),
              request: request,
              onDecision: host.approve,
            ),
          ),
      ];
      if (device != null && mode != null) {
        return SetupPage(
          title: 'Session active',
          desktop: true,
          width: 600,
          sections: [
            for (final notice in notices) ...[
              notice,
              const SizedBox(height: 24),
            ],
            _ActiveSession(host: host, device: device, mode: mode),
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
                  _HostDevices(host: host),
                  ...notices,
                ],
              );
              final settings = _HostSettings(
                key: _settingsKey,
                host: host,
                quality: _quality,
              );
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

class _HostDevices extends StatelessWidget {
  const _HostDevices({required this.host});

  final HostService host;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: 24,
    children: [
      const ScreenTitle('Connect a display', desktop: true),
      if (host.paired.isNotEmpty)
        Text(
          'On your phone, choose ${host.name}.',
          style: Theme.of(context).textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w200,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 8,
        children: [
          CloudButton(
            variant: host.paired.isEmpty
                ? CloudButtonVariant.primary
                : CloudButtonVariant.secondary,
            onPressed: host.listening
                ? () => showAdaptiveForm<void>(
                    context,
                    (_) => HostPairingDialog(host: host),
                  )
                : null,
            icon: const Icon(Icons.qr_code),
            child: const Text('Pair with QR code'),
          ),
          CloudButton(
            variant: CloudButtonVariant.secondary,
            onPressed: () => showDialog<void>(
              context: context,
              builder: (_) => PairedPhonesDialog(host: host),
            ),
            icon: const Icon(Icons.phone_android),
            child: const Text('Paired devices'),
          ),
        ],
      ),
      if (!host.listening || host.busy || host.paired.isNotEmpty)
        StatusText(
          !host.listening
              ? 'Starting local host…'
              : host.busy
              ? 'Updating display session…'
              : 'Waiting for a phone',
          icon: host.listening && !host.busy ? Icons.phone_android : Icons.sync,
        ),
    ],
  );
}

class _HostSettings extends StatelessWidget {
  const _HostSettings({super.key, required this.host, required this.quality});

  final HostService host;
  final ExpansibleController quality;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 24,
      children: [
        CloudPanel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 16,
            children: [
              const SectionHeading('Displays'),
              if (!host.canExtend)
                const Text('This computer supports Mirror only.'),
              if (host.displays.isNotEmpty)
                InputDecorator(
                  decoration: const InputDecoration(
                    labelText: 'Mirror display',
                  ),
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
              _ExtendMonitorSettings(host),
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
        ),
        CloudPanel(child: _StreamQuality(host, quality)),
        CloudPanel(child: _UsbAdapterSettings(host)),
      ],
    );
  }
}

class _StreamQuality extends StatelessWidget {
  const _StreamQuality(this.host, this.controller);

  final HostService host;
  final ExpansibleController controller;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final summary = [
      '${host.savedResolution.lines}p',
      if (host.supportsExtendQuality)
        switch (host.savedExtendQuality) {
          StreamResolution.p1080 => 'Smooth',
          StreamResolution.p720 => 'Lower bandwidth',
          StreamResolution.native => 'Native',
          StreamResolution.p540 => '540p',
        },
    ].join(' · ');
    return FocusRing(
      child: ExpansionTile(
        controller: controller,
        tilePadding: EdgeInsets.zero,
        shape: const Border(),
        collapsedShape: const Border(),
        title: const SectionHeading('Stream quality'),
        subtitle: Text(
          host.resolutionUnsaved || host.extendQualityUnsaved
              ? '$summary · Unsaved changes'
              : summary,
          style: type.bodySmall,
        ),
        children: [
          const SizedBox(height: 16),
          _StreamResolutionSelector(host),
          if (host.supportsExtendQuality) ...[
            const SizedBox(height: 16),
            _StreamResolutionSelector(host, extend: true),
          ],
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
      if (mode == DisplayMode.mirror) _StreamResolutionSelector(host),
      if (host.activeExtendDisplay case final display?) ...[
        _SessionDetail(
          label: 'Virtual monitor',
          value: '${display.monitor} px',
        ),
        _SessionDetail(label: 'Video target', value: '${display.video} px'),
        if (host.supportsExtendQuality)
          _StreamResolutionSelector(host, extend: true),
        if (display.fallbackReason case final reason?)
          StatusText(
            'Using a 1920 × 1080 monitor. $reason',
            icon: Icons.info_outline,
          ),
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
          InputDecorator(
            decoration: const InputDecoration(labelText: 'USB adapter'),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                value: selected,
                hint: const Text('Select an adapter'),
                isExpanded: true,
                onChanged: host.busy || host.pairing != null
                    ? null
                    : (id) {
                        if (id != null) host.refreshUsbAdapters(selection: id);
                      },
                items: [
                  const DropdownMenuItem(value: '', child: Text('Off')),
                  for (final adapter in usb.adapters)
                    DropdownMenuItem(
                      value: adapter.id,
                      child: Text(
                        '${adapter.name} · ${adapter.address}',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
              ),
            ),
          ),
        if (usb.error case final message?)
          StatusText(message, icon: Icons.info_outline),
        if (usb.address != null)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: CloudButton(
              variant: CloudButtonVariant.secondary,
              onPressed: host.busy
                  ? null
                  : () => showAdaptiveForm<void>(
                      context,
                      (_) => HostPairingDialog(
                        host: host,
                        transport: LinkTransport.usb,
                      ),
                    ),
              child: const Text('Pair over USB'),
            ),
          ),
      ],
    );
  }
}

class _ExtendMonitorSettings extends StatelessWidget {
  const _ExtendMonitorSettings(this.host);

  final HostService host;

  Future<void> _editSize(BuildContext context) async {
    final size = await showDialog<DisplaySize>(
      context: context,
      builder: (_) => _CustomMonitorSizeDialog(host.customExtendSize),
    );
    if (size != null && context.mounted) await host.saveExtendSize(size);
  }

  @override
  Widget build(BuildContext context) {
    final custom = host.customExtendSize;
    final enabled = host.listening && !host.busy && !host.savingExtendSize;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        InputDecorator(
          decoration: InputDecoration(
            labelText: 'Extend monitor size',
            enabled: enabled,
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<bool>(
              value: custom != null,
              isExpanded: true,
              onChanged: enabled
                  ? (useCustom) {
                      if (useCustom == true) {
                        _editSize(context);
                      } else if (useCustom == false) {
                        host.saveExtendSize(null);
                      }
                    }
                  : null,
              items: const [
                DropdownMenuItem(
                  value: false,
                  child: Text('Match client display'),
                ),
                DropdownMenuItem(value: true, child: Text('Custom size')),
              ],
            ),
          ),
        ),
        if (custom != null)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: CloudButton(
              variant: CloudButtonVariant.text,
              onPressed: enabled ? () => _editSize(context) : null,
              child: Text('Edit $custom px'),
            ),
          ),
        if (host.savingExtendSize)
          Semantics(
            liveRegion: true,
            child: const Text('Saving monitor size…'),
          ),
        if (host.extendSizeError case final error?)
          Semantics(
            liveRegion: true,
            child: StatusText(error, icon: Icons.error_outline),
          ),
      ],
    );
  }
}

class _CustomMonitorSizeDialog extends StatefulWidget {
  const _CustomMonitorSizeDialog(this.initialSize);

  final DisplaySize? initialSize;

  @override
  State<_CustomMonitorSizeDialog> createState() =>
      _CustomMonitorSizeDialogState();
}

class _CustomMonitorSizeDialogState extends State<_CustomMonitorSizeDialog> {
  late final _width = TextEditingController(
    text: '${(widget.initialSize ?? DisplaySize.fallback).width}',
  );
  late final _height = TextEditingController(
    text: '${(widget.initialSize ?? DisplaySize.fallback).height}',
  );
  String? _error;

  void _save() {
    final size = DisplaySize.parse({
      'width': int.tryParse(_width.text.trim()),
      'height': int.tryParse(_height.text.trim()),
    });
    if (size == null) {
      setState(
        () => _error =
            'Enter 320 to 4096 pixels per side, up to 8,847,360 total pixels.',
      );
      return;
    }
    Navigator.pop(context, size);
  }

  @override
  void dispose() {
    _width.dispose();
    _height.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Custom monitor size'),
    scrollable: true,
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        TextField(
          controller: _width,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Width in pixels'),
          keyboardType: TextInputType.number,
          textInputAction: TextInputAction.next,
        ),
        TextField(
          controller: _height,
          decoration: const InputDecoration(labelText: 'Height in pixels'),
          keyboardType: TextInputType.number,
          onSubmitted: (_) => _save(),
        ),
        if (_error case final error?)
          Semantics(
            liveRegion: true,
            child: StatusText(error, icon: Icons.error_outline),
          ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _save, child: const Text('Save')),
    ],
  );
}

class _StreamResolutionSelector extends StatelessWidget {
  const _StreamResolutionSelector(this.host, {this.extend = false});

  final bool extend;

  final HostService host;

  @override
  Widget build(BuildContext context) {
    final label = extend ? 'Extend video quality' : 'Mirror stream resolution';
    final selected = extend ? host.extendQuality : host.resolution;
    final updating = extend
        ? host.updatingExtendQuality
        : host.updatingResolution;
    final error = extend ? host.extendQualityError : host.resolutionError;
    final unsaved = extend ? host.extendQualityUnsaved : host.resolutionUnsaved;
    final select = extend ? host.selectExtendQuality : host.selectResolution;
    final presets = extend
        ? StreamResolution.extendPresets
        : StreamResolution.mirrorPresets;
    final enabled = host.listening && !host.busy && !updating;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        Semantics(
          label: label,
          child: InputDecorator(
            decoration: InputDecoration(labelText: label, enabled: enabled),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<StreamResolution>(
                value: selected,
                isExpanded: true,
                itemHeight: null,
                onChanged: enabled
                    ? (resolution) {
                        if (resolution != null) {
                          select(resolution);
                        }
                      }
                    : null,
                items: [
                  for (final resolution in presets)
                    DropdownMenuItem(
                      value: resolution,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Text(
                          extend
                              ? switch (resolution) {
                                  StreamResolution.p1080 => 'Smooth (1080p)',
                                  StreamResolution.p720 =>
                                    'Lower bandwidth (720p)',
                                  StreamResolution.native => 'Native',
                                  StreamResolution.p540 => '540p',
                                }
                              : '${resolution.lines}p',
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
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
