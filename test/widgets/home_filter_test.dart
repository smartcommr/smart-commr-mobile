import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/app/app.dart';

import '../helpers/boot.dart';

void main() {
  testWidgets('category chips filter the capture grid; All restores groups',
      (tester) async {
    await configureReadyDevice();

    await tester.pumpWidget(const SmartCommrApp());
    await tester.pumpAndSettle();
    await landOnCapture(tester);

    // Default: All — grouped view; MOB tiles above the fold, MON tiles
    // exist further down the scroll (not built in the viewport yet).
    expect(find.text('Community Mapping'), findsOneWidget); // MOB
    expect(find.text('Mobilization'), findsNWidgets(2)); // chip + header

    // Filter to Monitoring: only MON tiles, no section headers.
    await tester.tap(find.text('Monitoring').first);
    await tester.pumpAndSettle();
    expect(find.text('Action Tracker'), findsOneWidget);
    expect(find.text('Transition Tracker'), findsOneWidget);
    expect(find.text('Community Mapping'), findsNothing);
    // The category grew past the viewport when MON-03 landed, so this one has to be
    // scrolled to. Asserting on it matters: it is the tile *after* the two trackers,
    // and a filter that dropped the tail would look correct above the fold.
    // Dragged rather than `scrollUntilVisible`, which needs one Scrollable and the
    // shell has several (the tab body inside the nav scaffold).
    await tester.drag(find.text('Action Tracker'), const Offset(0, -260));
    await tester.pumpAndSettle();
    expect(find.text('Supervision Visit'), findsOneWidget);
    expect(find.text('Mobilization'), findsOneWidget); // chip only

    // Filter to Reporting. Two gates are off here and neither is this test's
    // subject: no DIP day is seeded, so the campaign gate (M-REP-004) hides the
    // tally and the revisit tool, and this handset has never opted into the
    // weekly and monthly reports. REP-05 is ungated either way and keeps the
    // category populated, so the chip shows it and never the "no campaign plan"
    // empty state. The gates themselves are covered by rep_context_gate_test.dart
    // and opt_in_tools_test.dart.
    await tester.tap(find.text('Reporting').first);
    await tester.pumpAndSettle();
    expect(find.text('House-to-House Tally'), findsNothing);
    expect(find.text('No campaign plan yet'), findsNothing);
    expect(find.text('Activity Report'), findsOneWidget);
    expect(find.text('Action Tracker'), findsNothing);

    // Back to All: grouped view returns.
    await tester.tap(find.text('All'));
    await tester.pumpAndSettle();
    expect(find.text('Community Mapping'), findsOneWidget);
    // The scroll offset from the drag above survives the filter round trip now
    // that Reporting has tiles of its own to scroll (it used to show a non-
    // scrolling empty state), so bring the top of the grid back before asking
    // for the section header beside the chip.
    await tester.drag(find.text('Community Mapping'), const Offset(0, 400));
    await tester.pumpAndSettle();
    expect(find.text('Mobilization'), findsNWidgets(2));
  });
}
