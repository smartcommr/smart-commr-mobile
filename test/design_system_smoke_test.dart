import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/theme/app_spacing.dart';
import 'package:smart_commr/core/widgets/big_primary_button.dart';
import 'package:smart_commr/core/widgets/big_segmented.dart';
import 'package:smart_commr/core/widgets/choice_tile.dart';
import 'package:smart_commr/core/widgets/counter_stepper.dart';
import 'package:smart_commr/core/widgets/pin_pad.dart';

Widget _wrap(Widget child) =>
    MaterialApp(home: Scaffold(body: Center(child: child)));

void main() {
  testWidgets('BigPrimaryButton fires and clears the primary touch floor',
      (tester) async {
    // Was 64 dp. The Figma library sets `size/button-primary` to 56, so the
    // floor moved with it — deliberately, as part of the UI revamp, and not
    // silently: this assertion is pinned to the token rather than to a literal
    // so the two can never drift apart again. 56 still clears M-SYS-041's 48 dp
    // minimum, which is what `androidTapTargetGuideline` in accessibility_test
    // enforces independently.
    var tapped = false;
    await tester.pumpWidget(_wrap(
      BigPrimaryButton(label: 'Send', onPressed: () => tapped = true),
    ));
    expect(tester.getSize(find.byType(FilledButton)).height,
        greaterThanOrEqualTo(AppSpacing.touchPrimary));
    expect(AppSpacing.touchPrimary, greaterThanOrEqualTo(48));
    await tester.tap(find.text('Send'));
    expect(tapped, isTrue);
  });

  testWidgets('ChoiceTile toggles selection visuals', (tester) async {
    var selected = false;
    await tester.pumpWidget(_wrap(StatefulBuilder(
      builder: (context, setState) => ChoiceTile(
        label: 'Hausa',
        selected: selected,
        onTap: () => setState(() => selected = !selected),
      ),
    )));
    // The design draws the unselected state as an empty ring — a bordered
    // shape, not an icon — and the selected state as a filled disc carrying a
    // tick. So the check is: no tick before, a tick after, and the semantics
    // `selected` flag tracks both. Asserting on semantics as well as on the
    // glyph keeps this meaningful for a screen-reader user, for whom the shape
    // change is invisible.
    // `isSemantics`, not `matchesSemantics`: the latter is exhaustive about
    // actions, and InkWell contributes a focus action that is beside the point
    // here.
    Matcher isSelected(bool v) =>
        isSemantics(isSelected: v, isButton: true, label: 'Hausa');

    expect(find.byIcon(Icons.check_rounded), findsNothing);
    expect(tester.getSemantics(find.byType(ChoiceTile)), isSelected(false));

    await tester.tap(find.text('Hausa'));
    await tester.pump();

    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    expect(tester.getSemantics(find.byType(ChoiceTile)), isSelected(true));
  });

  testWidgets('BigSegmented selects exactly one value', (tester) async {
    String? value;
    await tester.pumpWidget(_wrap(StatefulBuilder(
      builder: (context, setState) => BigSegmented<String>(
        options: const [
          SegmentOption(value: 'yes', label: 'Yes'),
          SegmentOption(value: 'no', label: 'No'),
        ],
        value: value,
        onChanged: (v) => setState(() => value = v),
      ),
    )));
    await tester.tap(find.text('No'));
    await tester.pump();
    expect(value, 'no');
  });

  testWidgets('CounterStepper clamps at min and max', (tester) async {
    var value = 0;
    await tester.pumpWidget(_wrap(StatefulBuilder(
      builder: (context, setState) => CounterStepper(
        label: 'Children under 5',
        value: value,
        min: 0,
        max: 1,
        onChanged: (v) => setState(() => value = v),
      ),
    )));
    // At min: minus disabled.
    await tester.tap(find.byIcon(Icons.remove_rounded));
    await tester.pump();
    expect(value, 0);
    // Increment to max.
    await tester.tap(find.byIcon(Icons.add_rounded));
    await tester.pump();
    expect(value, 1);
    // At max: plus disabled.
    await tester.tap(find.byIcon(Icons.add_rounded));
    await tester.pump();
    expect(value, 1);
  });

  testWidgets('the PIN pad fits the narrow floor without overflowing',
      (tester) async {
    // Found on hardware, not here: the keypad's columns were fixed at 108 dp,
    // which is 324 across three — eight more than fits inside a 360 dp screen's
    // gutters. The device drew the yellow "RIGHT OVERFLOWED BY 8.0 PIXELS"
    // stripe across it.
    //
    // Nothing caught it because the lock screen is an Overlay above the
    // Navigator, so it is not on the route walk `hausa_layout_test` and
    // `accessibility_test` drive. This test exists to cover that gap directly,
    // at the narrowest width the app supports and inside the same gutters the
    // lock screen uses.
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(_wrap(
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.screenX),
        child: PinPad(onCompleted: (_) {}),
      ),
    ));
    await tester.pump();

    expect(tester.takeException(), isNull,
        reason: 'The PIN pad overflowed at 360 dp. It must divide the width it '
            'is given rather than claim a fixed one.');
    expect(find.text('1'), findsOneWidget);
    expect(find.text('0'), findsOneWidget);
  });
}
