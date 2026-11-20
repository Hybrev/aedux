import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../session/local_link.dart';
import '../session/receiver_controller.dart';
import 'shared.dart';
import 'viewer.dart';

class ReceiverPage extends StatelessWidget {
  const ReceiverPage(this.receiver, {super.key});
  final ReceiverController receiver;

  Future<void> _pair(
    BuildContext context, {
    PairInvite? invite,
    DiscoveredHost? nearby,
  }) async {
    final details = await showDialog<(PairInvite, String)>(
      context: context,
      builder: (context) => _PairDialog(invite: invite, nearby: nearby),
    );
    if (details != null) await receiver.pair(details.$1, details.$2);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: receiver,
    builder: (context, _) {
      final selected = receiver.selected;
      if (receiver.viewing) return Viewer(receiver);
      return SetupPage(
        title: 'Connect to a computer',
        sections: [
          if (receiver.message case final message?) StatusText(message),
          if (receiver.pairing)
            TextButton(
              onPressed: receiver.cancelPairing,
              child: const Text('Cancel pairing'),
            ),
          Text(
            'Paired computers',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          if (receiver.known.isEmpty)
            const StatusText('No paired computers yet.'),
          for (final host in receiver.known.values)
            ListTile(
              title: Text(host.name),
              subtitle: Text(host.host.address),
              selected: host.host.pin == selected?.host.pin,
              selectedTileColor: mist,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
              onTap: receiver.pairing ? null : () => receiver.select(host),
              trailing: TextButton(
                onPressed: receiver.pairing
                    ? null
                    : () => receiver.forget(host),
                child: const Text('Forget'),
              ),
            ),
          if (selected != null) ...[
            const SizedBox(height: 16),
            Text('Display mode', style: Theme.of(context).textTheme.titleLarge),
            RadioGroup<DisplayMode>(
              groupValue: receiver.mode,
              onChanged: (mode) {
                if (mode != null) receiver.selectMode(mode);
              },
              child: Column(
                children: [
                  const RadioListTile(
                    value: DisplayMode.mirror,
                    title: Text('Mirror'),
                  ),
                  RadioListTile(
                    value: DisplayMode.extend,
                    enabled: receiver.canExtend,
                    title: const Text('Extend'),
                    subtitle: receiver.canExtend
                        ? null
                        : const Text('Unavailable on this computer'),
                  ),
                ],
              ),
            ),
            FilledButton(
              onPressed: receiver.pairing ? null : receiver.connect,
              child: const Text('Connect'),
            ),
          ],
          const SizedBox(height: 24),
          Text(
            'Nearby computers',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          if (receiver.searching)
            const StatusText('Searching for computers…')
          else if (receiver.nearby.every(
            (host) => receiver.known.containsKey(host.host.pin),
          ))
            const StatusText('No new computers found.'),
          for (final host in receiver.nearby)
            if (!receiver.known.containsKey(host.host.pin))
              ListTile(
                title: Text(host.name),
                subtitle: Text(host.host.address),
                onTap: receiver.pairing
                    ? null
                    : () => _pair(context, nearby: host),
              ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              TextButton(
                onPressed: receiver.searching ? null : receiver.discover,
                child: const Text('Search again'),
              ),
              FilledButton(
                onPressed: receiver.pairing
                    ? null
                    : () async {
                        final invite = await Navigator.of(context)
                            .push<PairInvite>(
                              MaterialPageRoute(
                                builder: (_) => const _Scanner(),
                              ),
                            );
                        if (invite != null && context.mounted) {
                          await _pair(context, invite: invite);
                        }
                      },
                child: const Text('Scan pairing code'),
              ),
              TextButton(
                onPressed: receiver.pairing ? null : () => _pair(context),
                child: const Text('Enter code manually'),
              ),
            ],
          ),
        ],
      );
    },
  );
}

class _PairDialog extends StatefulWidget {
  const _PairDialog({this.invite, this.nearby});
  final PairInvite? invite;
  final DiscoveredHost? nearby;

  @override
  State<_PairDialog> createState() => _PairDialogState();
}

class _PairDialogState extends State<_PairDialog> {
  late final TextEditingController _address = TextEditingController(
    text: widget.nearby?.host.address,
  );
  final _code = TextEditingController();
  final _name = TextEditingController(text: 'Android phone');
  String? _error;

  @override
  void dispose() {
    _address.dispose();
    _code.dispose();
    _name.dispose();
    super.dispose();
  }

  void _submit() {
    try {
      final phone = _name.text.trim();
      if (phone.isEmpty || phone.length > 80) {
        throw const LinkException('Enter a phone name up to 80 characters.');
      }
      final invitation =
          widget.invite ?? PairInvite.fromManual(_address.text, _code.text);
      if (widget.nearby case final nearby?) {
        if (!nearby.host.pin.startsWith(invitation.host.pin)) {
          throw const LinkException(
            'The code belongs to a different computer.',
          );
        }
      }
      Navigator.pop(context, (invitation, phone));
    } on LinkException catch (failure) {
      setState(() => _error = failure.message);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Pair this phone'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _name,
            decoration: const InputDecoration(labelText: 'Phone name'),
          ),
          if (widget.invite == null) ...[
            const SizedBox(height: 12),
            TextField(
              controller: _address,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: const InputDecoration(labelText: 'Computer address'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _code,
              autocorrect: false,
              textCapitalization: TextCapitalization.characters,
              decoration: const InputDecoration(labelText: 'Pairing code'),
              onSubmitted: (_) => _submit(),
            ),
          ],
          if (_error case final error?) StatusText(error),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _submit, child: const Text('Request pairing')),
    ],
  );
}

class _Scanner extends StatefulWidget {
  const _Scanner();

  @override
  State<_Scanner> createState() => _ScannerState();
}

class _ScannerState extends State<_Scanner> {
  String? _error;
  bool _finished = false;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Scan pairing code')),
    body: SafeArea(
      child: Column(
        children: [
          Expanded(
            child: MobileScanner(
              onDetect: (capture) {
                if (_finished) return;
                final raw = capture.barcodes.firstOrNull?.rawValue;
                if (raw == null) return;
                try {
                  final invite = PairInvite.fromQr(raw);
                  _finished = true;
                  Navigator.pop(context, invite);
                } on LinkException catch (failure) {
                  setState(() => _error = failure.message);
                }
              },
              errorBuilder: (context, error) => const Center(
                child: Text(
                  'Camera unavailable. Enter the pairing code manually.',
                ),
              ),
            ),
          ),
          if (_error case final error?) StatusText(error),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Back to pairing'),
          ),
        ],
      ),
    ),
  );
}
