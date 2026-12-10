import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voidweaver/widgets/retry_message.dart';

void main() {
  testWidgets('shows the message and calls back on Retry', (tester) async {
    var retries = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RetryMessage(message: 'Offline', onRetry: () => retries++),
        ),
      ),
    );

    expect(find.text('Offline'), findsOneWidget);
    expect(find.bySemanticsLabel('Error'), findsOneWidget);
    expect(retries, 0);

    await tester.tap(find.text('Retry'));
    expect(retries, 1);
  });

  testWidgets('a long message wraps instead of overflowing', (tester) async {
    tester.view.physicalSize = const Size(300, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RetryMessage(message: 'It failed. ' * 40, onRetry: () {}),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
  });
}
