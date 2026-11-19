import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/app/app.dart';

import 'helpers/boot.dart';

void main() {
  testWidgets('the app boots, reaches the grid and switches language',
      (tester) async {
    await configureReadyDevice();

    await tester.pumpWidget(const SmartCommrApp());
    await tester.pumpAndSettle();
    await landOnCapture(tester);

    // Home is the front door as of the navigation change; the grid is a tab.
    expect(find.text('Community Mapping'), findsOneWidget);
    expect(find.text('Stakeholder Mapping'), findsOneWidget);

    // More → Settings → switch to Hausa → UI strings change instantly
    // (M-SYS-040). Settings left the bottom nav with the navigation change and
    // is now one level in, which is exactly the walk a worker makes.
    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Hausa'));
    await tester.pumpAndSettle();
    expect(find.text('Saituna'), findsWidgets); // screen title

    // Back to capture: tool labels now Hausa — and the pinned filter-chip
    // header must have rebuilt too (regression: stale-locale chips).
    await landOnCapture(tester);
    await tester.pumpAndSettle();
    expect(find.text("Taswirar Al'umma"), findsOneWidget);
    expect(find.text('Duka'), findsOneWidget); // "All" chip
    expect(find.text('All'), findsNothing);
  });
}
