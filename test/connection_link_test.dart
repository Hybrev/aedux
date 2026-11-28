import 'package:aedux/session/display_size.dart';
import 'package:aedux/session/local_link.dart';
import 'package:aedux/session/receiver_controller.dart';
import 'package:aedux/ui/app_motion.dart';
import 'package:aedux/ui/receiver_page.dart';
import 'package:aedux/ui/shared.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _LinkReceiver extends ReceiverController {
  ConnectionInvite? requestedInvite;

  @override
  Future<void> connectQr(
    ConnectionInvite invite, {
    String? nearbyRequest,
    required DisplaySize? Function() readDisplaySize,
  }) async {
    requestedInvite = invite;
  }
}

void main() {
  for (final reduceMotion in [false, true]) {
    testWidgets('Pairing route honors Reduce Motion ($reduceMotion)', (
      tester,
    ) async {
      final receiver = _LinkReceiver();
      addTearDown(receiver.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: aeduxTheme(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(disableAnimations: reduceMotion),
            child: child!,
          ),
          home: ReceiverPage(receiver),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Use connection link'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      final route = ModalRoute.of(tester.element(find.byType(TextField)))!;
      expect(
        route.transitionDuration,
        reduceMotion ? Duration.zero : AppMotion.content,
      );
      expect(route.animation!.value, reduceMotion ? 1 : lessThan(1));
      await tester.pumpAndSettle();
      expect(route.animation!.value, 1);
    });
  }

  testWidgets('Receiver can paste an invitation and request approval', (
    tester,
  ) async {
    final receiver = _LinkReceiver();
    addTearDown(receiver.dispose);
    final invite = ConnectionInvite(
      HostAddress('192.0.2.1', tokenDigest(randomToken())),
      randomToken(),
    );
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') {
        return {'text': ' ${invite.qr} '};
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    await tester.pumpWidget(
      MaterialApp(theme: aeduxTheme(), home: ReceiverPage(receiver)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Use connection link'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'invalid link');
    await tester.tap(find.text('Request approval'));
    await tester.pumpAndSettle();
    expect(
      find.text('Copy a new connection link from Aedux on your computer.'),
      findsOneWidget,
    );
    expect(receiver.requestedInvite, isNull);

    await tester.tap(find.text('Paste link'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Request approval'));
    await tester.pumpAndSettle();

    expect(receiver.requestedInvite?.qr, invite.qr);
    expect(find.text('Nearby computers'), findsOneWidget);
  });
}
