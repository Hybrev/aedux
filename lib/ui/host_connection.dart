import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../session/host_service.dart';
import '../session/local_link.dart';
import 'app_motion.dart';
import 'display_panes.dart';
import 'shared.dart';

class HostConnectionRoute extends RawDialogRoute<void> {
  HostConnectionRoute(BuildContext context, this.host)
    : _reduceMotion = MediaQuery.disableAnimationsOf(context),
      super(
        settings: const RouteSettings(name: 'host-connection'),
        barrierDismissible: false,
        barrierColor: Colors.black54,
        traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
        anchorPoint: largestPane(MediaQuery.of(context)).center,
        pageBuilder: (context, _, _) => _HostConnectionDialog(host),
      );

  final HostService host;
  final bool _reduceMotion;

  static bool isNeeded(HostService host) =>
      host.listening &&
      host.canExtend &&
      host.connectedDevice == null &&
      (host.connectionPrompt != null || host.inviteTransport != null);

  @override
  Duration get transitionDuration =>
      _reduceMotion ? Duration.zero : AppMotion.dialogEnter;

  @override
  Duration get reverseTransitionDuration =>
      _reduceMotion ? Duration.zero : AppMotion.dialogExit;

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (MediaQuery.disableAnimationsOf(context)) return child;
    final progress = animation.drive(CurveTween(curve: AppMotion.curve));
    return FadeTransition(
      opacity: progress,
      child: ScaleTransition(
        scale: progress.drive(Tween<double>(begin: 0.96, end: 1)),
        child: child,
      ),
    );
  }
}

class _HostConnectionDialog extends StatefulWidget {
  const _HostConnectionDialog(this.host);

  final HostService host;

  @override
  State<_HostConnectionDialog> createState() => _HostConnectionDialogState();
}

typedef _DialogStep = ({
  Object id,
  String title,
  Widget body,
  VoidCallback dismiss,
});

class _HostConnectionDialogState extends State<_HostConnectionDialog> {
  _DialogStep? _lastStep;
  ConnectionPrompt? _responding;

  HostService get host => widget.host;

  Future<void> _decide(ConnectionPrompt prompt, bool approved) async {
    if (_responding == prompt ||
        !HostConnectionRoute.isNeeded(host) ||
        host.connectionPrompt != prompt) {
      return;
    }
    setState(() => _responding = prompt);
    try {
      await host.decideConnection(prompt, approved);
    } finally {
      if (mounted && _responding == prompt) {
        setState(() => _responding = null);
      }
    }
  }

  void _closeQr(LinkTransport transport) {
    if (HostConnectionRoute.isNeeded(host) &&
        host.connectionPrompt == null &&
        host.inviteTransport == transport) {
      host.closeConnectionQr(transport);
    }
  }

  _DialogStep? _currentStep() {
    if (!HostConnectionRoute.isNeeded(host)) return null;
    if (host.connectionPrompt case final prompt?) {
      return (
        id: (prompt.id, prompt.generateQr),
        title: prompt.generateQr
            ? 'Generate a connection QR for ${prompt.name}?'
            : 'Start Extend with ${prompt.name}?',
        body: _HostApproval(
          prompt: prompt,
          responding: _responding == prompt,
          error: host.error,
          onDecision: (approved) => _decide(prompt, approved),
        ),
        dismiss: () => unawaited(_decide(prompt, false)),
      );
    }
    if (host.inviteTransport case final transport?) {
      void close() => _closeQr(transport);
      return (
        id: transport,
        title: 'Connect over ${transport.label}',
        body: _HostConnectionQr(
          key: ValueKey(transport),
          host: host,
          transport: transport,
          onClose: close,
        ),
        dismiss: close,
      );
    }
    return null;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: host,
    builder: (context, _) {
      final current = ModalRoute.isActiveOf(context) == true
          ? _currentStep()
          : null;
      final step = current ?? _lastStep;
      if (step == null) return const SizedBox.shrink();
      // Keep the last step visible during the route's exit animation.
      _lastStep = step;
      final active = current != null;
      final reduceMotion = MediaQuery.disableAnimationsOf(context);
      final contents = MotionEntrance(
        trigger: step.id,
        animateOnMount: false,
        child: SingleChildScrollView(
          key: ValueKey(step.id),
          primary: false,
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 16,
            children: [
              Semantics(
                namesRoute: true,
                header: true,
                liveRegion: true,
                child: Text(
                  step.title,
                  style: Theme.of(context).textTheme.headlineMedium,
                ),
              ),
              step.body,
            ],
          ),
        ),
      );
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && active) step.dismiss();
        },
        child: CallbackShortcuts(
          bindings: {
            if (active)
              const SingleActivator(LogicalKeyboardKey.escape): step.dismiss,
          },
          child: Focus(
            autofocus: true,
            skipTraversal: true,
            canRequestFocus: active,
            descendantsAreFocusable: active,
            child: IgnorePointer(
              ignoring: !active,
              child: ExcludeSemantics(
                excluding: !active,
                child: SafeArea(
                  child: Dialog(
                    constraints: const BoxConstraints(maxWidth: 480),
                    insetPadding: const EdgeInsets.all(24),
                    insetAnimationDuration: reduceMotion
                        ? Duration.zero
                        : AppMotion.feedback,
                    backgroundColor: Theme.of(context).colorScheme.surface,
                    surfaceTintColor: Colors.transparent,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: LayoutBuilder(
                      builder: (context, bounds) => KeepFocusVisible(
                        constraints: bounds,
                        child: contents,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

class _HostConnectionQr extends StatefulWidget {
  const _HostConnectionQr({
    super.key,
    required this.host,
    required this.transport,
    required this.onClose,
  });

  final HostService host;
  final LinkTransport transport;
  final VoidCallback onClose;

  @override
  State<_HostConnectionQr> createState() => _HostConnectionQrState();
}

class _HostConnectionQrState extends State<_HostConnectionQr> {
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
            const MotionEntrance(
              duration: AppMotion.feedback,
              offset: Offset(0, 4),
              child: StatusText('Connection link copied', icon: Icons.check),
            ),
          const Text('Expires after 3 minutes.'),
        ] else
          const StatusText(
            'No connection address available.',
            icon: Icons.info_outline,
          ),
        CloudButton(
          variant: CloudButtonVariant.secondary,
          onPressed: widget.onClose,
          child: const Text('Close QR'),
        ),
      ],
    );
  }
}

class _HostApproval extends StatelessWidget {
  const _HostApproval({
    required this.prompt,
    required this.responding,
    required this.error,
    required this.onDecision,
  });

  final ConnectionPrompt prompt;
  final bool responding;
  final String? error;
  final ValueChanged<bool> onDecision;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: 16,
    children: [
      if (!prompt.generateQr) Text('Connection over ${prompt.transport.label}'),
      if (error case final message?)
        StatusText(message, icon: Icons.error_outline),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          CloudButton(
            variant: CloudButtonVariant.secondary,
            onPressed: responding ? null : () => onDecision(false),
            child: const Text('Decline'),
          ),
          CloudButton(
            onPressed: responding ? null : () => onDecision(true),
            child: Text(
              prompt.generateQr
                  ? responding
                        ? 'Generating QR…'
                        : 'Generate QR'
                  : 'Approve',
            ),
          ),
        ],
      ),
    ],
  );
}
