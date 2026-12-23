import 'package:deer_detector/main.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('shows the title and the mute button toggles', (tester) async {
    await tester.pumpWidget(const DeerDetectorApp());
    // Unit tests have no camera plugin, so startup fails gracefully.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('DeerDetector'), findsOneWidget);
    expect(tester.takeException(), isNull);

    expect(find.byTooltip('Mute alerts'), findsOneWidget);
    await tester.tap(find.byTooltip('Mute alerts'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byTooltip('Unmute alerts'), findsOneWidget);
  });
}
